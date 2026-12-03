"""Scanner configuration: defaults, overridden by a JSON file (/etc/warwalker/scanner.json)."""

import json
import logging
import os
from dataclasses import asdict, dataclass, field, fields
from typing import Dict, List, Optional

from .model import DEFAULT_FIELDS

log = logging.getLogger(__name__)

DEFAULT_CONFIG_PATH = "/etc/warwalker/scanner.json"


@dataclass
class Config:
    data_dir: str = "/var/lib/warwalker"
    # "full" = 6E stick + GPS + compass, "lite" = onboard Wi-Fi/BLE only (e.g. a
    # reflashed pwnagotchi), "auto" = detect at start (see hardware.py)
    profile: str = "auto"
    # "auto" = single core (Pi Zero W) -> e-ink every 10 s, scans every 2 s
    low_power: str = "auto"
    # interface -> bands it scans (None = every band it reports)
    wifi_ifaces: Dict[str, Optional[List[str]]] = field(
        default_factory=lambda: {"wlan1": None, "wlan0": ["2.4"]})
    scan_interval: float = 1.0
    passive_scan: bool = False
    # Bluetooth controller for the phone link AND BLE scanning: "auto" = the
    # onboard (non-USB) one, or a name like "hci1" (see btadapter.py)
    bt_adapter: str = "auto"
    gatt: bool = True
    gpsd_host: str = "127.0.0.1"
    gpsd_port: int = 2947
    pisugar_host: str = "127.0.0.1"
    pisugar_port: int = 8423
    # battery backend: auto | pisugar | upslite | none (see battery.py)
    battery: str = "auto"
    upslite_charge_pin: int = 4        # BCM; UPS-Lite drives it high while charging
    i2c_bus: int = 1
    compass_declination: float = 2.5   # Austin, TX (degrees east); set for your area
    compass_mount_offset: float = 0.0
    button_prev_pin: int = 5           # BCM numbers, see README "Wiring"
    button_next_pin: int = 6
    display: str = "epd"               # epd | png | none
    # Waveshare 2.13" revision: auto | V2 | V3 | V4 (auto = selftest's pick, else V4)
    epd_model: str = "auto"
    epd_model_file: str = "/etc/warwalker/epd-model"
    png_dir: str = ""                  # for display=png
    partial_every: float = 5.0
    full_every: float = 180.0
    # defaults for settings the phone can change (persisted in data_dir/settings.json)
    flip: bool = False
    fields: List[str] = field(default_factory=lambda: list(DEFAULT_FIELDS))
    bands: Dict[str, bool] = field(default_factory=lambda: {"2.4": True, "5": True, "6": True, "ble": True})
    units: str = "km"
    set_clock: bool = True             # apply the phone's `time` command to the system clock

    @classmethod
    def load(cls, path: Optional[str] = None) -> "Config":
        cfg = cls()
        path = path or DEFAULT_CONFIG_PATH
        if os.path.exists(path):
            with open(path) as f:
                data = json.load(f)
            known = {f.name for f in fields(cls)}
            if "ble_adapter" in data:  # old name of bt_adapter
                v = data.pop("ble_adapter")
                if "bt_adapter" not in data:
                    log.warning("config key ble_adapter is now bt_adapter")
                    data["bt_adapter"] = v
            for k, v in data.items():
                if k in known:
                    setattr(cfg, k, v)
                else:
                    log.warning("unknown config key %s", k)
        return cfg

    def to_dict(self) -> dict:
        return asdict(self)
