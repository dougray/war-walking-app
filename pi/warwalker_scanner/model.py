"""Everything the e-ink pages show, as one plain snapshot (built by the app,
or by the demo/fixtures). Pages are pure functions of this model."""

from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

LatLon = Tuple[float, float]

DEFAULT_FIELDS = ["dist", "time", "pace", "hr", "elev", "heading", "wifi", "ble", "new", "fresh"]


@dataclass
class SkySat:
    az: float
    el: float
    used: bool
    prn: Optional[int] = None


@dataclass
class ScreenModel:
    # header
    clock: str = "--:--"
    battery: Optional[int] = None
    charging: bool = False
    battery_shown: bool = True          # False = no battery backend: the header hides the icon
    # lite profile (no GPS module, no 6E stick): position comes from the phone
    lite: bool = False
    phone_pos: Optional[LatLon] = None  # phone's position, only while we have no fix of our own
    phone_acc: Optional[float] = None
    # GPS
    fix: int = 0
    lat: Optional[float] = None
    lon: Optional[float] = None
    alt: Optional[float] = None
    acc: Optional[float] = None
    speed: Optional[float] = None
    sats_used: int = 0
    sats: List[SkySat] = field(default_factory=list)
    last_pos: Optional[LatLon] = None   # last known position (map keeps centring on it without a fix)
    # heading
    heading: Optional[float] = None
    heading_src: str = "none"
    # route
    route_points: List[LatLon] = field(default_factory=list)
    turn_dir: Optional[str] = None
    turn_street: str = ""
    turn_pos: Optional[LatLon] = None
    dist_to_turn: Optional[float] = None
    bearing_to_turn: Optional[float] = None
    # coverage from the phone + our own track
    scanned: List[List[LatLon]] = field(default_factory=list)
    fresh: List[List[LatLon]] = field(default_factory=list)
    track: List[LatLon] = field(default_factory=list)
    recent_nets: List[Tuple[LatLon, bool]] = field(default_factory=list)  # (where found, new this run)
    map_m_per_px: float = 2.5
    # counts
    counts: Dict[str, int] = field(default_factory=lambda: {"2.4": 0, "5": 0, "6": 0, "ble": 0})
    last_scan: Dict[str, int] = field(default_factory=lambda: {"2.4": 0, "5": 0, "6": 0, "ble": 0})
    new_nets: Optional[int] = None
    fresh_pct: Optional[float] = None   # 0..1
    # trip (phone stats when connected, else our own)
    dist_m: float = 0.0
    moving_s: float = 0.0
    pace_s_per_km: Optional[float] = None
    hr: Optional[int] = None
    fields: List[str] = field(default_factory=lambda: list(DEFAULT_FIELDS))
    units: str = "km"
    rows: int = 0
    # link / health
    adapter_ok: bool = False
    phone: bool = False
    log_ok: bool = False
    scanning: bool = False              # a logging session is running (compass shows the radar sweep)
    # overlays
    menu: Optional[List[str]] = None
    menu_index: int = 0
    calibrating_s: Optional[int] = None
    flip: bool = False

    @property
    def has_fix(self) -> bool:
        return self.fix >= 2 and self.lat is not None and self.lon is not None

    @property
    def wifi_total(self) -> int:
        return self.counts.get("2.4", 0) + self.counts.get("5", 0) + self.counts.get("6", 0)

    @property
    def nets_total(self) -> int:
        return self.wifi_total + self.counts.get("ble", 0)
