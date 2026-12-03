"""Small geodesy helpers (WGS84 sphere approximation, good to well under 1 % at walking scale)."""

import math
from typing import Iterable, List, Optional, Sequence, Tuple

EARTH_R = 6371008.8  # mean Earth radius, metres

LatLon = Tuple[float, float]


def haversine_m(a: LatLon, b: LatLon) -> float:
    lat1, lon1 = math.radians(a[0]), math.radians(a[1])
    lat2, lon2 = math.radians(b[0]), math.radians(b[1])
    dlat, dlon = lat2 - lat1, lon2 - lon1
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * EARTH_R * math.asin(min(1.0, math.sqrt(h)))


def bearing_deg(a: LatLon, b: LatLon) -> float:
    """Initial great-circle bearing from a to b, 0..360 (0 = north, clockwise)."""
    lat1, lat2 = math.radians(a[0]), math.radians(b[0])
    dlon = math.radians(b[1] - a[1])
    x = math.sin(dlon) * math.cos(lat2)
    y = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dlon)
    return math.degrees(math.atan2(x, y)) % 360.0


def destination(a: LatLon, bearing: float, dist_m: float) -> LatLon:
    lat1, lon1 = math.radians(a[0]), math.radians(a[1])
    brg = math.radians(bearing)
    d = dist_m / EARTH_R
    lat2 = math.asin(math.sin(lat1) * math.cos(d) + math.cos(lat1) * math.sin(d) * math.cos(brg))
    lon2 = lon1 + math.atan2(math.sin(brg) * math.sin(d) * math.cos(lat1),
                             math.cos(d) - math.sin(lat1) * math.sin(lat2))
    return (math.degrees(lat2), (math.degrees(lon2) + 540.0) % 360.0 - 180.0)


def to_local_m(origin: LatLon, p: LatLon) -> Tuple[float, float]:
    """Equirectangular projection: (east_m, north_m) of p relative to origin."""
    k = math.cos(math.radians(origin[0]))
    east = math.radians(p[1] - origin[1]) * EARTH_R * k
    north = math.radians(p[0] - origin[0]) * EARTH_R
    return east, north


def path_length_m(points: Sequence[LatLon]) -> float:
    return sum(haversine_m(points[i], points[i + 1]) for i in range(len(points) - 1))


_POINTS = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]


def compass_point(deg: float) -> str:
    return _POINTS[int(((deg % 360) + 22.5) // 45) % 8]


def format_ddm(value: Optional[float], is_lat: bool) -> str:
    """Degrees + decimal minutes, handheld-GPS style: N 30°16.742' / W097°44.318'."""
    if value is None:
        return "--"
    hemi = ("N" if value >= 0 else "S") if is_lat else ("E" if value >= 0 else "W")
    v = abs(value)
    deg = int(v)
    minutes = (v - deg) * 60.0
    if round(minutes, 3) >= 60.0:
        deg += 1
        minutes = 0.0
    if is_lat:
        return "%s %02d°%06.3f'" % (hemi, deg, minutes)
    return "%s%03d°%06.3f'" % (hemi, deg, minutes)


def angle_diff(a: float, b: float) -> float:
    """Signed smallest difference a-b in degrees, -180..180."""
    return (a - b + 180.0) % 360.0 - 180.0


def circular_mean(angles: Iterable[float]) -> Optional[float]:
    s = c = 0.0
    n = 0
    for a in angles:
        s += math.sin(math.radians(a))
        c += math.cos(math.radians(a))
        n += 1
    if n == 0 or (abs(s) < 1e-9 and abs(c) < 1e-9):
        return None
    return math.degrees(math.atan2(s, c)) % 360.0


def nearest_index(points: List[LatLon], p: LatLon) -> int:
    best, best_d = 0, float("inf")
    for i, q in enumerate(points):
        d = haversine_m(p, q)
        if d < best_d:
            best, best_d = i, d
    return best
