"""BLE advertisement scanning through BlueZ with bleak (same controller that serves GATT)."""

import asyncio
import logging
from dataclasses import dataclass
from typing import Callable, Optional

log = logging.getLogger(__name__)


@dataclass
class BleDevice:
    mac: str
    name: str
    rssi: int
    mfr: Optional[int] = None  # Bluetooth SIG company id of the first manufacturer-data entry


def from_bleak(device, adv) -> BleDevice:
    mfr = None
    if adv is not None and getattr(adv, "manufacturer_data", None):
        mfr = int(next(iter(adv.manufacturer_data.keys())))
    name = (getattr(adv, "local_name", None) or getattr(device, "name", None) or "")
    if name == device.address.replace(":", "-"):  # BlueZ fills unnamed devices with the address
        name = ""
    rssi = getattr(adv, "rssi", None)
    if rssi is None:
        rssi = getattr(device, "rssi", -100)
    return BleDevice(device.address.lower(), name, int(rssi), mfr)


def scanner_kwargs(adapter: str, bleak_version: Optional[str] = None) -> dict:
    """BleakScanner arguments that pick the BlueZ adapter.

    bleak < 3 takes ``adapter="hci0"``; bleak 3 deprecates that (FutureWarning)
    in favour of ``bluez={"adapter": "hci0"}``, which older releases ignore.
    """
    if bleak_version is None:
        try:
            from importlib.metadata import version
            bleak_version = version("bleak")
        except Exception:
            bleak_version = "0"
    try:
        major = int(bleak_version.split(".")[0])
    except ValueError:
        major = 0
    return {"bluez": {"adapter": adapter}} if major >= 3 else {"adapter": adapter}


class BleScanner:
    def __init__(self, adapter: str = "hci0") -> None:
        self.adapter = adapter
        self.ok = False
        self.last_count = 0
        self._seen_window = set()
        self._stop = False

    async def run(self, on_device: Callable[[BleDevice], None]) -> None:
        try:
            from bleak import BleakScanner  # lazy
        except ImportError:
            log.warning("bleak not installed, BLE scanning disabled")
            return

        def cb(device, adv):
            d = from_bleak(device, adv)
            self._seen_window.add(d.mac)
            on_device(d)

        while not self._stop:
            try:
                async with BleakScanner(detection_callback=cb, **scanner_kwargs(self.adapter)):
                    self.ok = True
                    while not self._stop:
                        self._seen_window = set()
                        await asyncio.sleep(5.0)
                        self.last_count = len(self._seen_window)
            except Exception as e:  # adapter busy/reset; retry
                self.ok = False
                log.warning("BLE scan: %s", e)
                await asyncio.sleep(5.0)

    def stop(self) -> None:
        self._stop = True
