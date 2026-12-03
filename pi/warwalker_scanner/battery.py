"""Battery backends: PiSugar (2 or 3, through pisugar-server), UPS-Lite (MAX17040 /
MAX17048 fuel gauge on I2C), or none.

``battery`` in scanner.json: "auto" | "pisugar" | "upslite" | "none".
"auto" probes, in this order:

1. pisugar-server installed or answering on its TCP port, or a PiSugar on I2C
   (PiSugar 3 MCU at 0x57, PiSugar 2 at 0x75)          -> "pisugar"
2. a fuel gauge at 0x36 (UPS-Lite v1.2 / v1.3)            -> "upslite"
3. nothing                                                -> "none" (header hides the battery)

Every backend looks like PiSugar to the app: ``.battery`` (Battery),
``poll()``, plus ``has_rtc`` / ``has_buttons`` so the clock and the button
listener are only wired to a PiSugar.

UPS-Lite: MAX17040/MAX17048 at 0x36. VCELL (reg 0x02) and SOC (reg 0x04) are
16-bit big-endian. VCELL: the top 12 bits in 1.25 mV steps on the MAX17040,
the full 16 bits in 78.125 uV steps on the MAX17048, which is the same number
(1.25 mV / 16). SOC: high byte = %, low byte = 1/256 %. The UPS-Lite drives
GPIO4 high while the USB charger is plugged in (v1.2+).
"""

import asyncio
import logging
import os
import shutil
import socket
from typing import Callable, List, Optional

from .pisugar import Battery, PiSugar

log = logging.getLogger(__name__)

BACKENDS = ("auto", "pisugar", "upslite", "none")
PISUGAR3_ADDR = 0x57
PISUGAR2_ADDR = 0x75
UPSLITE_ADDR = 0x36
REG_VCELL, REG_SOC, REG_MODE, REG_VERSION = 0x02, 0x04, 0x06, 0x08


def parse_vcell(msb: int, lsb: int) -> float:
    """VCELL register bytes -> volts (MAX17040 and MAX17048 alike)."""
    return round((((msb & 0xFF) << 8) | (lsb & 0xFF)) * 78.125e-6, 3)


def parse_soc(msb: int, lsb: int) -> float:
    """SOC register bytes -> percent (may read a little over 100 when full)."""
    return (msb & 0xFF) + (lsb & 0xFF) / 256.0


def soc_percent(msb: int, lsb: int) -> int:
    return max(0, min(100, int(round(parse_soc(msb, lsb)))))


class UpsLite:
    """UPS-Lite fuel gauge reader (smbus2), charge detect on a GPIO (gpiozero)."""

    has_rtc = False
    has_buttons = False
    name = "UPS-Lite"

    def __init__(self, bus_num: int = 1, addr: int = UPSLITE_ADDR, charge_pin: Optional[int] = 4,
                 smbus_factory: Optional[Callable] = None, gpio_factory: Optional[Callable] = None) -> None:
        self.bus_num, self.addr, self.charge_pin = bus_num, addr, charge_pin
        self._smbus_factory = smbus_factory
        self._gpio_factory = gpio_factory
        self._bus = None
        self._charge = None
        self._charge_tried = False
        self.battery = Battery()
        self.voltage: Optional[float] = None
        self.available = False
        self._stop = False

    def _open(self):
        if self._bus is None:
            factory = self._smbus_factory
            if factory is None:
                from smbus2 import SMBus
                factory = SMBus
            self._bus = factory(self.bus_num)
        return self._bus

    def _reg(self, reg: int) -> List[int]:
        return list(self._open().read_i2c_block_data(self.addr, reg, 2))

    def _charging(self) -> Optional[bool]:
        if self.charge_pin is None:
            return None
        if self._charge is None and not self._charge_tried:
            self._charge_tried = True
            try:
                factory = self._gpio_factory
                if factory is None:
                    from gpiozero import DigitalInputDevice

                    def factory(pin):
                        # the UPS-Lite drives the pin; no pull, active high
                        return DigitalInputDevice(pin, pull_up=None, active_state=True)
                self._charge = factory(self.charge_pin)
            except Exception as e:
                log.info("UPS-Lite charge detect on GPIO%s unavailable: %s", self.charge_pin, e)
        if self._charge is None:
            return None
        try:
            return bool(self._charge.value)
        except Exception:
            return None

    def quick_start(self) -> None:
        """Restart the fuel gauge's SOC estimate from the cell voltage (optional;
        wrong under load, so not done by default)."""
        self._open().write_i2c_block_data(self.addr, REG_MODE, [0x40, 0x00])

    def read(self) -> Battery:
        try:
            v = self._reg(REG_VCELL)
            s = self._reg(REG_SOC)
        except Exception as e:
            if self.available:
                log.warning("UPS-Lite read failed: %s", e)
            self.available = False
            self._bus = None
            return self.battery
        self.available = True
        self.voltage = parse_vcell(v[0], v[1])
        self.battery.percent = soc_percent(s[0], s[1])
        ch = self._charging()
        if ch is not None:
            self.battery.charging = self.battery.plugged = ch
        return self.battery

    async def refresh(self) -> Battery:
        return self.read()

    async def poll(self, interval: float = 30.0) -> None:
        while not self._stop:
            self.read()
            await asyncio.sleep(interval)

    async def listen_buttons(self, on_button) -> None:  # no button on a UPS-Lite
        return None

    def stop(self) -> None:
        self._stop = True


def pisugar_server_present(host: str = "127.0.0.1", port: int = 8423, timeout: float = 0.5) -> bool:
    if shutil.which("pisugar-server") or os.path.exists("/etc/systemd/system/pisugar-server.service") \
            or os.path.exists("/lib/systemd/system/pisugar-server.service"):
        return True
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def detect(bus_num: int = 1, *, smbus_factory: Optional[Callable] = None,
           server_present: Optional[Callable[[], bool]] = None) -> str:
    """'pisugar' | 'upslite' | 'none' from an I2C probe and pisugar-server presence."""
    from .hardware import i2c_present
    present = server_present if server_present is not None else pisugar_server_present
    if present():
        return "pisugar"
    if i2c_present(bus_num, PISUGAR3_ADDR, smbus_factory) or i2c_present(bus_num, PISUGAR2_ADDR, smbus_factory):
        return "pisugar"
    if i2c_present(bus_num, UPSLITE_ADDR, smbus_factory):
        return "upslite"
    return "none"


def resolve(setting: str, bus_num: int = 1, **kw) -> str:
    s = (setting or "auto").lower()
    if s in ("pisugar", "upslite", "none"):
        return s
    if s != "auto":
        log.warning("unknown battery backend %r, detecting", setting)
    b = detect(bus_num, **kw)
    log.info("battery backend: %s (auto-detected)", b)
    return b


def make(backend: str, cfg):
    """The battery object for a resolved backend, or None."""
    if backend == "pisugar":
        return PiSugar(cfg.pisugar_host, cfg.pisugar_port)
    if backend == "upslite":
        return UpsLite(cfg.i2c_bus, charge_pin=cfg.upslite_charge_pin)
    return None


def main(argv=None) -> int:
    """`python -m warwalker_scanner.battery [setting]`: print the backend and a reading (selftest)."""
    import sys
    args = list(sys.argv[1:] if argv is None else argv)
    backend = resolve(args[0] if args else "auto")
    print("backend %s" % backend)
    if backend == "upslite":
        u = UpsLite()
        b = u.read()
        if u.available:
            print("reading %s%% %.2fV charging=%s" % (b.percent, u.voltage or 0.0,
                                                       "?" if u._charge is None else b.charging))
        else:
            print("reading none")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
