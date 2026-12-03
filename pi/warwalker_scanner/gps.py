"""GPS via gpsd's JSON protocol (TCP 2947): TPV for the fix, SKY for satellites."""

import asyncio
import json
import logging
import math
import time
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional

log = logging.getLogger(__name__)


@dataclass
class Satellite:
    prn: int
    az: float
    el: float
    snr: float = 0.0
    used: bool = False
    gnss: str = "GP"


@dataclass
class GpsState:
    fix: int = 0          # 0/1 = none, 2 = 2D, 3 = 3D (gpsd TPV "mode")
    lat: Optional[float] = None
    lon: Optional[float] = None
    alt: Optional[float] = None
    acc: Optional[float] = None    # horizontal accuracy estimate, metres
    hdop: Optional[float] = None
    speed: Optional[float] = None  # m/s
    course: Optional[float] = None # degrees true
    time_ms: Optional[int] = None  # GPS time, for clock sync without the phone
    sats: List[Satellite] = field(default_factory=list)
    updated: float = 0.0           # monotonic time of last TPV

    @property
    def has_fix(self) -> bool:
        return self.fix >= 2 and self.lat is not None and self.lon is not None

    @property
    def sats_used(self) -> int:
        return sum(1 for s in self.sats if s.used)

    def to_status(self) -> Dict[str, Any]:
        r = lambda v, n: None if v is None else round(v, n)
        return {"fix": self.fix if self.has_fix else 0, "sats": self.sats_used,
                "lat": r(self.lat, 6) if self.has_fix else None,
                "lon": r(self.lon, 6) if self.has_fix else None,
                "alt": r(self.alt, 1) if self.has_fix else None,
                "acc": r(self.acc, 1) if self.has_fix else None,
                "hdop": r(self.hdop, 1), "speed": r(self.speed, 2), "course": r(self.course, 1)}


_GNSS = {0: "GP", 1: "SB", 2: "GA", 3: "BD", 4: "IM", 5: "QZ", 6: "GL", 7: "IR"}


def _f(v: Any) -> Optional[float]:
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    if isinstance(v, float) and math.isnan(v):
        return None
    return float(v)


def apply_report(state: GpsState, rep: Dict[str, Any], now: Optional[float] = None) -> bool:
    """Update state from one gpsd JSON report. Returns True if it changed anything."""
    cls = rep.get("class")
    if cls == "TPV":
        mode = int(rep.get("mode", 0) or 0)
        state.fix = mode
        if mode >= 2:
            state.lat, state.lon = _f(rep.get("lat")), _f(rep.get("lon"))
            alt = _f(rep.get("altMSL"))
            state.alt = alt if alt is not None else _f(rep.get("alt"))
            if mode < 3:
                state.alt = None
            eph = _f(rep.get("eph"))
            epx, epy = _f(rep.get("epx")), _f(rep.get("epy"))
            if eph is not None:
                state.acc = eph
            elif epx is not None and epy is not None:
                state.acc = max(epx, epy)
            else:
                state.acc = epx if epx is not None else epy
            state.speed = _f(rep.get("speed"))
            state.course = _f(rep.get("track"))
        else:
            state.lat = state.lon = state.alt = state.acc = None
            state.speed = state.course = None
        t = rep.get("time")
        if isinstance(t, str):
            state.time_ms = parse_iso_ms(t)
        state.updated = now if now is not None else time.monotonic()
        return True
    if cls == "SKY":
        sats = rep.get("satellites")
        if isinstance(sats, list):
            out = []
            for s in sats:
                az, el = _f(s.get("az")), _f(s.get("el"))
                if az is None or el is None or el < 0:
                    continue
                out.append(Satellite(prn=int(s.get("PRN", 0) or 0), az=az, el=el,
                                     snr=_f(s.get("ss")) or 0.0, used=bool(s.get("used")),
                                     gnss=_GNSS.get(s.get("gnssid", 0), "GP")))
            state.sats = out
        hdop = _f(rep.get("hdop"))
        if hdop is not None:
            state.hdop = hdop
        return True
    return False


def parse_iso_ms(t: str) -> Optional[int]:
    """gpsd time ("2026-11-06T14:15:02.123Z", any number of fraction digits) -> epoch ms."""
    import calendar
    import re
    m = re.match(r"^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d+))?Z?$", t.strip())
    if not m:
        return None
    y, mo, d, h, mi, s = (int(x) for x in m.groups()[:6])
    frac = m.group(7) or "0"
    ms = int((frac + "000")[:3])
    return calendar.timegm((y, mo, d, h, mi, s, 0, 0, 0)) * 1000 + ms


class GpsdClient:
    """Keeps a GpsState fresh from gpsd; reconnects forever."""

    def __init__(self, state: GpsState, host: str = "127.0.0.1", port: int = 2947,
                 stale_after: float = 5.0) -> None:
        self.state = state
        self.host, self.port = host, port
        self.stale_after = stale_after
        self.connected = False
        self._stop = False

    async def run(self) -> None:
        while not self._stop:
            try:
                reader, writer = await asyncio.open_connection(self.host, self.port)
                writer.write(b'?WATCH={"enable":true,"json":true};\n')
                await writer.drain()
                self.connected = True
                while not self._stop:
                    line = await asyncio.wait_for(reader.readline(), timeout=self.stale_after)
                    if not line:
                        break
                    try:
                        apply_report(self.state, json.loads(line))
                    except ValueError:
                        continue
                writer.close()
            except (OSError, asyncio.TimeoutError) as e:
                log.debug("gpsd: %s", e)
            self.connected = False
            self.state.fix = 0
            await asyncio.sleep(2.0)

    def stop(self) -> None:
        self._stop = True
