"""What the scanner is running on: hardware profile, Pi model, CPU budget.

Two hardware profiles (``profile`` in scanner.json):

- ``"full"``: the purpose-built scanner. Pi Zero 2 W + MT7921AU Wi-Fi 6E stick
  (``wlan1``, 2.4 / 5 / 6 GHz) + BN-880 GPS (gpsd) and compass (I2C).
- ``"lite"``: any Pi with only its onboard radios, e.g. a reflashed
  pwnagotchi (Pi Zero W or Zero 2 W, Waveshare 2.13" e-ink, maybe a UPS-Lite).
  Wi-Fi is the onboard ``wlan0`` (2.4 GHz), scanned in managed mode with
  ``iw scan`` while it can stay connected to the home network. BLE is the
  onboard controller. No GPS and no compass: rows go out with a null fix and
  the phone geotags them (spec, "rows with no GPS fix").
- ``"auto"`` (default): ``full`` if the 6E stick or a compass is present at
  start, else ``lite``. install.sh writes an explicit profile, so a full
  build whose stick is unplugged at boot does not silently turn into ``lite``.

``low_power`` ("auto" | "on" | "off"): on a single-core CPU (Pi Zero W, ARMv6)
the e-ink refreshes at most every 10 s and Wi-Fi scans at most every 2 s.
"""

import glob
import logging
import os
import re
from typing import Callable, Iterable, Optional, Tuple

log = logging.getLogger(__name__)

PROFILES = ("auto", "full", "lite")
# MT7921AU sticks: MediaTek reference id and the NETGEAR A8000 (see selftest.sh)
MT7921_USB_IDS = {("0e8d", "7961"), ("0846", "9060")}
MAG_ADDRS = (0x0D, 0x1E)  # QMC5883L, HMC5883L (compass.py)

LOW_POWER_PARTIAL_EVERY = 10.0
LOW_POWER_SCAN_INTERVAL = 2.0
LITE_SCAN_INTERVAL = 2.0   # wlan0 is also the home connection: scan it gently


def read_text(path: str) -> str:
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", errors="replace").replace("\x00", "").strip()
    except OSError:
        return ""


def pi_model(path: str = "/proc/device-tree/model") -> str:
    """'Raspberry Pi Zero W Rev 1.1', 'Raspberry Pi Zero 2 W Rev 1.0', or '' off a Pi."""
    return read_text(path)


def model_slug(model: str) -> str:
    """The hello `model` string: 'pi-zero-2w', 'pi-zero-w', 'pi-3b' ... (default pi-zero-2w)."""
    m = model.lower()
    if not m:
        return "pi-zero-2w"
    if "zero 2" in m:
        return "pi-zero-2w"
    if "zero w" in m:
        return "pi-zero-w"
    if "zero" in m:
        return "pi-zero"
    g = re.search(r"raspberry pi (\d+)\s*(model\s*)?([ab]\+?)?", m)
    if g:
        return "pi-%s%s" % (g.group(1), (g.group(3) or "").replace("+", "plus"))
    return re.sub(r"[^a-z0-9]+", "-", m).strip("-")[:32] or "pi"


def cpu_count() -> int:
    try:
        return len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        return os.cpu_count() or 1


def usb_ids(root: str = "/sys/bus/usb/devices") -> Iterable[Tuple[str, str]]:
    for d in glob.glob(os.path.join(root, "*")):
        v, p = read_text(os.path.join(d, "idVendor")), read_text(os.path.join(d, "idProduct"))
        if v and p:
            yield v.lower(), p.lower()


def mt7921_present(root: str = "/sys/bus/usb/devices") -> bool:
    return any(i in MT7921_USB_IDS for i in usb_ids(root))


def i2c_present(bus_num: int, addr: int, smbus_factory: Optional[Callable] = None) -> bool:
    """True if something ACKs at addr. smbus_factory(bus_num) -> SMBus-like (tests pass a fake)."""
    try:
        if smbus_factory is None:
            from smbus2 import SMBus
            smbus_factory = SMBus
        bus = smbus_factory(bus_num)
    except Exception:
        return False
    try:
        bus.read_byte(addr)
        return True
    except Exception:
        return False
    finally:
        try:
            bus.close()
        except Exception:
            pass


def detect_profile(i2c_bus: int = 1, *, usb_root: str = "/sys/bus/usb/devices",
                   net_root: str = "/sys/class/net", smbus_factory: Optional[Callable] = None) -> str:
    if mt7921_present(usb_root) or os.path.exists(os.path.join(net_root, "wlan1")):
        return "full"
    if any(i2c_present(i2c_bus, a, smbus_factory) for a in MAG_ADDRS):
        return "full"
    return "lite"


def resolve_profile(setting: str, i2c_bus: int = 1, **kw) -> str:
    s = (setting or "auto").lower()
    if s in ("full", "lite"):
        return s
    if s != "auto":
        log.warning("unknown profile %r, detecting", setting)
    p = detect_profile(i2c_bus, **kw)
    log.info("hardware profile: %s (auto-detected)", p)
    return p


def apply_profile(cfg, profile: str) -> None:
    """Adjust a Config in place for the profile. Only ever narrows what runs."""
    if profile != "lite":
        return
    ifaces = {k: v for k, v in (cfg.wifi_ifaces or {}).items() if k == "wlan0"}
    cfg.wifi_ifaces = ifaces or {"wlan0": ["2.4"]}
    cfg.scan_interval = max(cfg.scan_interval, LITE_SCAN_INTERVAL)


def low_power_wanted(setting, ncpu: Optional[int] = None) -> bool:
    s = str(setting).lower() if setting is not None else "auto"
    if s in ("on", "true", "1", "yes"):
        return True
    if s in ("off", "false", "0", "no"):
        return False
    return (ncpu if ncpu is not None else cpu_count()) <= 1


def apply_low_power(cfg, ncpu: Optional[int] = None) -> bool:
    """On a single-core Pi: e-ink every 10 s, Wi-Fi scans at most every 2 s. Returns whether applied."""
    if not low_power_wanted(getattr(cfg, "low_power", "auto"), ncpu):
        return False
    cfg.partial_every = max(cfg.partial_every, LOW_POWER_PARTIAL_EVERY)
    cfg.scan_interval = max(cfg.scan_interval, LOW_POWER_SCAN_INTERVAL)
    log.info("low-power mode (single core): e-ink every %.0f s, Wi-Fi scan every %.0f s",
             cfg.partial_every, cfg.scan_interval)
    return True


def main(argv=None) -> int:
    """`python -m warwalker_scanner.hardware [profile]`: print what the scanner would pick (selftest)."""
    import sys
    args = list(sys.argv[1:] if argv is None else argv)
    setting = args[0] if args else "auto"
    model = pi_model()
    print("model %s (%s)" % (model or "unknown", model_slug(model)))
    print("cpus %d%s" % (cpu_count(), " (low-power mode)" if low_power_wanted("auto") else ""))
    print("mt7921 %s" % ("yes" if mt7921_present() else "no"))
    print("profile %s" % resolve_profile(setting))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
