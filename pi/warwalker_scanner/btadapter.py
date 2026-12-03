"""Which Bluetooth controller the scanner uses (GATT link + BLE scanning).

The Pi Zero 2 W's own controller sits on the UART (serdev, bus "serial"); on
other Pis it can be SDIO. The MT7921AU Wi-Fi 6E stick (NETGEAR A8000, ALFA
AWUS036AXM) is a Wi-Fi + Bluetooth combo, so btusb may register a second
controller, and whichever registers first becomes hci0. We therefore pick the
controller from sysfs instead of assuming hci0:

- ``bt_adapter`` in scanner.json names one ("hci1") -> that one, always.
- ``"auto"`` (default) -> the lowest-numbered controller NOT on USB. If only
  USB controllers exist yet, wait a little for the onboard one to register,
  then fall back to the lowest-numbered controller, then to hci0.

One controller does both jobs: the stick's Bluetooth shares its radio with the
Wi-Fi we scan 6 GHz on, so we keep it idle rather than scan BLE on it.
"""

import asyncio
import logging
import os
import re
from dataclasses import dataclass
from typing import List, Optional, Tuple

log = logging.getLogger(__name__)

AUTO = "auto"
DEFAULT = "hci0"
_HCI = re.compile(r"^hci(\d+)$")


@dataclass
class Controller:
    name: str     # hciN, also the BlueZ object /org/bluez/hciN
    bus: str      # "serial" (UART), "sdio", "usb", ... or "unknown"
    path: str     # resolved sysfs device path

    @property
    def index(self) -> int:
        m = _HCI.match(self.name)
        return int(m.group(1)) if m else 1 << 30

    @property
    def usb(self) -> bool:
        return self.bus == "usb" or "/usb" in self.path

    def describe(self) -> str:
        return "%s (%s)" % (self.name, "USB" if self.usb else
                            {"serial": "onboard UART", "sdio": "onboard SDIO"}.get(self.bus, self.bus))


def list_controllers(sysfs: str = "/sys") -> List[Controller]:
    """Every hciN in <sysfs>/class/bluetooth, sorted by index."""
    base = os.path.join(sysfs, "class", "bluetooth")
    try:
        names = os.listdir(base)
    except OSError:
        return []
    out = []
    for name in names:
        if not _HCI.match(name):
            continue  # skip e.g. hci0:12 connection entries
        dev = os.path.join(base, name, "device")
        path = os.path.realpath(dev if os.path.exists(dev) else os.path.join(base, name))
        bus = "unknown"
        sub = os.path.join(dev, "subsystem")
        if os.path.exists(sub):
            bus = os.path.basename(os.path.realpath(sub))
        out.append(Controller(name, bus, path))
    return sorted(out, key=lambda c: c.index)


def choose(setting: Optional[str], controllers: List[Controller],
           allow_usb: bool = True) -> Tuple[Optional[str], str]:
    """(adapter, why). adapter is None when auto mode should keep waiting
    (no onboard controller yet and allow_usb is False)."""
    setting = (setting or AUTO).strip()
    if setting.lower() != AUTO:
        if any(c.name == setting for c in controllers):
            return setting, "bt_adapter=%s from the config" % setting
        return setting, "bt_adapter=%s from the config (not present yet)" % setting
    onboard = [c for c in controllers if not c.usb]
    if onboard:
        return onboard[0].name, "auto: onboard controller %s" % onboard[0].describe()
    if not allow_usb:
        return None, "auto: no onboard controller yet"
    if controllers:
        return controllers[0].name, "auto: no onboard controller, using %s" % controllers[0].describe()
    return DEFAULT, "auto: no controller in sysfs, assuming %s" % DEFAULT


async def resolve(setting: Optional[str], sysfs: str = "/sys", wait: float = 20.0,
                  poll: float = 1.0) -> str:
    """Pick the controller, waiting up to `wait` s for the onboard one to show up."""
    loop = asyncio.get_running_loop()
    deadline = loop.time() + wait
    while True:
        ctrls = list_controllers(sysfs)
        last = loop.time() >= deadline
        name, why = choose(setting, ctrls, allow_usb=last)
        if name is not None:
            log.info("Bluetooth controller %s (%s); found: %s", name, why,
                     ", ".join(c.describe() for c in ctrls) or "none")
            return name
        await asyncio.sleep(poll)


def main(argv=None) -> int:
    """`python -m warwalker_scanner.btadapter [setting]`: print found + chosen (for selftest.sh)."""
    import sys
    args = sys.argv[1:] if argv is None else argv
    ctrls = list_controllers()
    for c in ctrls:
        print("found %s %s" % (c.describe(), c.path))
    name, why = choose(args[0] if args else AUTO, ctrls)
    print("chosen %s %s" % (name, why))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
