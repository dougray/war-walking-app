"""Fakes for --simulate: a walker looping around downtown Austin through a
made-up neighbourhood of access points and BLE gadgets.

The fake `iw` runner prints real `iw dev <iface> scan` text, so simulate mode
exercises the same parser as the Pi. GPS, compass, battery and buttons are
plain objects with the same surface the app uses.
"""

import asyncio
import math
import random
import time
from dataclasses import dataclass
from typing import Callable, List, Optional, Tuple

from .ble import BleDevice
from .geo import EARTH_R, LatLon, bearing_deg, haversine_m, path_length_m
from .gps import GpsState, Satellite
from .pisugar import Battery
from .wifi import band_for_freq

CENTER = (30.2672, -97.7431)


def offset(origin: LatLon, east_m: float, north_m: float) -> LatLon:
    lat = origin[0] + math.degrees(north_m / EARTH_R)
    lon = origin[1] + math.degrees(east_m / (EARTH_R * math.cos(math.radians(origin[0]))))
    return (lat, lon)


# A loop of city blocks (east, north metres from CENTER), ~1.6 km around.
LOOP_EN = [(-200, -150), (200, -150), (200, 0), (350, 0), (350, 250), (-200, 250), (-200, -150)]
STREETS = ["Congress Ave", "W 6th St", "Lavaca St", "W 8th St", "Colorado St", "Brazos St"]


@dataclass
class FakeAp:
    bssid: str
    ssid: str
    freq: int
    pos: LatLon
    auth: str      # "open" | "wpa2" | "wpa3" | "trans" | "wep" | "eap"
    power: float   # dBm at 1 m


@dataclass
class FakeBle:
    mac: str
    name: str
    mfr: Optional[int]
    pos: LatLon


class SimWorld:
    """Walker position as a function of time, plus the radio neighbourhood."""

    def __init__(self, seed: int = 7, speed: float = 2.8, speedup: float = 1.0,
                 clock: Callable[[], float] = time.monotonic) -> None:
        self.rng = random.Random(seed)
        self.speed = speed * speedup
        self.clock = clock
        self.t0 = clock()
        self.loop = [offset(CENTER, e, n) for e, n in LOOP_EN]
        self.loop_len = path_length_m(self.loop)
        self.aps = self._make_aps(320)
        self.ble = self._make_ble(120)

    def _mac(self) -> str:
        """Random unicast, locally administered MAC (first octet x2/x6/xA/xE), so
        an invented network can never collide with a real vendor (OUI) address."""
        b = [self.rng.randrange(256) for _ in range(6)]
        b[0] = (b[0] & 0xFC) | 0x02
        return ":".join("%02x" % x for x in b)

    def _make_aps(self, n: int) -> List[FakeAp]:
        names = ["NETGEAR", "linksys", "ATT", "Spectrum", "xfinitywifi", "HEB-Guest", "Cafe",
                 "DIRECT-roku", "HP-Print", "Home", "Casa", "TP-Link_", "Starbucks WiFi", "UT Guest"]
        aps = []
        for i in range(n):
            pos = offset(CENTER, self.rng.uniform(-300, 450), self.rng.uniform(-250, 350))
            r = self.rng.random()
            freq = (self.rng.choice([2412, 2437, 2462]) if r < 0.55 else
                    self.rng.choice([5180, 5200, 5240, 5745, 5785]) if r < 0.93 else
                    self.rng.choice([5975, 6135, 6295, 6455]))
            auth = ("wpa3" if freq > 5925 else
                    self.rng.choice(["wpa2"] * 6 + ["trans", "open", "wep", "eap", "wpa3"]))
            ssid = "%s%02d" % (self.rng.choice(names), i % 97)
            if self.rng.random() < 0.06:
                ssid = ""  # hidden
            elif self.rng.random() < 0.03:
                ssid = 'Bob\'s "Fast", WiFi'
            aps.append(FakeAp(self._mac(), ssid, freq, pos, auth, self.rng.uniform(-35, -25)))
        return aps

    def _make_ble(self, n: int) -> List[FakeBle]:
        kinds = [("Fitbit", 224), ("", 76), ("JBL Flip 5", 87), ("Tile", None), ("", 6), ("[TV] Samsung", 117)]
        out = []
        for _ in range(n):
            name, mfr = self.rng.choice(kinds)
            out.append(FakeBle(self._mac(), name, mfr,
                               offset(CENTER, self.rng.uniform(-300, 450), self.rng.uniform(-250, 350))))
        return out

    # -- walker ---------------------------------------------------------
    def distance(self) -> float:
        return ((self.clock() - self.t0) * self.speed) % self.loop_len

    def position(self) -> Tuple[LatLon, float]:
        """(lat/lon, course) along the loop."""
        d = self.distance()
        for a, b in zip(self.loop, self.loop[1:]):
            seg = haversine_m(a, b)
            if d <= seg:
                f = d / seg if seg else 0.0
                return (a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f), bearing_deg(a, b)
            d -= seg
        return self.loop[0], 0.0

    def route_command(self) -> dict:
        turns = []
        for i in range(1, len(self.loop) - 1):
            a, b, c = self.loop[i - 1], self.loop[i], self.loop[i + 1]
            delta = (bearing_deg(b, c) - bearing_deg(a, b) + 540) % 360 - 180
            turns.append({"lat": b[0], "lon": b[1], "dir": "right" if delta > 0 else "left",
                          "street": STREETS[i % len(STREETS)]})
        turns.append({"lat": self.loop[-1][0], "lon": self.loop[-1][1], "dir": "arrive", "street": "Start"})
        return {"cmd": "route", "name": "Sim loop", "points": [list(p) for p in self.loop], "turns": turns}

    def streets_command(self) -> dict:
        scanned = [[list(offset(CENTER, -200, -150)), list(offset(CENTER, -200, 250))],
                   [list(offset(CENTER, -300, 100)), list(offset(CENTER, 450, 100))]]
        fresh = [[list(offset(CENTER, 0, -250)), list(offset(CENTER, 0, 350))],
                 [list(offset(CENTER, 350, -250)), list(offset(CENTER, 350, 350))],
                 [list(offset(CENTER, -300, -150)), list(offset(CENTER, 450, -150))]]
        return {"cmd": "streets", "scanned": scanned, "fresh": fresh}

    # -- radio ----------------------------------------------------------
    @staticmethod
    def rssi_at(power: float, freq: int, dist: float, rng: random.Random) -> int:
        # free-space-ish path loss with a city exponent and some fading
        fspl = 20 * math.log10(max(1.0, dist)) * 1.6 + (0 if freq < 3000 else 6 if freq < 5925 else 10)
        return int(round(power - fspl + rng.gauss(0, 3)))

    def visible_aps(self, bands: Optional[List[str]] = None) -> List[Tuple[FakeAp, int]]:
        pos, _ = self.position()
        out = []
        for ap in self.aps:
            if bands is not None and band_for_freq(ap.freq) not in bands:
                continue
            rssi = self.rssi_at(ap.power, ap.freq, haversine_m(pos, ap.pos), self.rng)
            if rssi >= -92:
                out.append((ap, rssi))
        return out

    def visible_ble(self) -> List[Tuple[FakeBle, int]]:
        pos, _ = self.position()
        out = []
        for dev in self.ble:
            rssi = self.rssi_at(-28, 2402, haversine_m(pos, dev.pos), self.rng)
            if rssi >= -95:
                out.append((dev, rssi))
        return out


# ----------------------------------------------------------------- fake iw

_RSN = {
    "wpa2": "PSK", "wpa3": "SAE", "trans": "PSK SAE", "eap": "IEEE 802.1X",
}


def _escape_ssid(ssid: str) -> str:
    raw = ssid.encode("utf-8")
    out = []
    for i, b in enumerate(raw):
        c = chr(b)
        if 0x20 < b < 0x7f and c != "\\":
            out.append(c)
        elif b == 0x20 and 0 < i < len(raw) - 1:
            out.append(" ")
        else:
            out.append("\\x%02x" % b)
    return "".join(out)


def format_iw_bss(iface: str, bssid: str, ssid: str, freq: int, rssi: int, auth: str,
                  seen_ms: int = 100) -> str:
    """One BSS block exactly as `iw dev <iface> scan` prints it."""
    privacy = auth != "open"
    caps = "ESS Privacy ShortSlotTime (0x0411)" if privacy else "ESS ShortSlotTime (0x0401)"
    lines = [
        "BSS %s(on %s)" % (bssid, iface),
        "\tlast seen: %d.%03ds [boottime]" % (int(time.monotonic()), seen_ms),
        "\tTSF: 0 usec (0d, 00:00:00)",
        "\tfreq: %.1f" % freq,
        "\tbeacon interval: 100 TUs",
        "\tcapability: %s" % caps,
        "\tsignal: %.2f dBm" % rssi,
        "\tlast seen: %d ms ago" % seen_ms,
        "\tInformation elements from Probe Response frame:",
        "\tSSID: %s" % (_escape_ssid(ssid) if ssid else "\\x00" * 8),
        "\tSupported rates: 6.0* 9.0 12.0* 18.0 24.0* 36.0 48.0 54.0 ",
    ]
    if auth in _RSN:
        lines += ["\tRSN:\t * Version: 1", "\t\t * Group cipher: CCMP", "\t\t * Pairwise ciphers: CCMP",
                  "\t\t * Authentication suites: %s" % _RSN[auth],
                  "\t\t * Capabilities: 16-PTKSA-RC 1-GTKSA-RC (0x000c)"]
    return "\n".join(lines) + "\n"


class FakeIwRunner:
    """Async callable with the same signature as wifi.run_iw_scan."""

    def __init__(self, world: SimWorld, bands_by_iface: dict, delay: float = 0.3) -> None:
        self.world = world
        self.bands_by_iface = bands_by_iface
        self.delay = delay

    async def __call__(self, iface: str) -> str:
        await asyncio.sleep(self.delay)  # a real scan takes a few seconds; keep sim snappy
        bands = self.bands_by_iface.get(iface)
        return "".join(format_iw_bss(iface, ap.bssid, ap.ssid, ap.freq, rssi, ap.auth)
                       for ap, rssi in self.world.visible_aps(bands))


# ----------------------------------------------------------------- other fakes

FAKE_SKY = [(340, 55), (60, 66), (250, 70), (165, 50), (120, 40), (290, 75), (45, 30), (300, 35),
            (200, 80), (10, 8), (100, 12)]


class FakeGps:
    def __init__(self, world: SimWorld, state: GpsState, cold_start_s: float = 2.0) -> None:
        self.world, self.state = world, state
        self.cold_start_s = cold_start_s
        self.connected = True

    def tick(self) -> None:
        st = self.state
        st.sats = [Satellite(i + 1, az, el, 30.0, i < 9) for i, (az, el) in enumerate(FAKE_SKY)]
        if self.world.clock() - self.world.t0 < self.cold_start_s:
            st.fix = 1
            st.lat = st.lon = st.alt = st.acc = st.speed = st.course = None
            return
        (lat, lon), course = self.world.position()
        st.fix, st.lat, st.lon = 3, lat, lon
        st.alt = 162.0 + 4 * math.sin(self.world.distance() / 120.0)
        st.acc, st.hdop = 4.0, 0.9
        st.speed, st.course = self.world.speed, course
        st.time_ms = int(time.time() * 1000)
        st.updated = time.monotonic()

    async def run(self) -> None:
        while True:
            self.tick()
            await asyncio.sleep(1.0)

    def stop(self) -> None:
        pass


class FakeBleScanner:
    def __init__(self, world: SimWorld) -> None:
        self.world = world
        self.ok = True
        self.last_count = 0

    async def run(self, on_device: Callable[[BleDevice], None]) -> None:
        while True:
            seen = self.world.visible_ble()
            self.last_count = len(seen)
            for dev, rssi in seen:
                on_device(BleDevice(dev.mac, dev.name, rssi, dev.mfr))
            await asyncio.sleep(2.0)

    def stop(self) -> None:
        pass


class FakeMagnetometer:
    """Reports the field a level magnetometer would see while facing the GPS course."""
    name = "fake"

    def __init__(self, world: SimWorld) -> None:
        self.world = world

    def read(self):
        _, course = self.world.position()
        a = math.radians(course)
        return (300 * math.cos(a), 300 * math.sin(a), -400.0)


class FakePiSugar:
    def __init__(self, start_pct: int = 78) -> None:
        self.battery = Battery(start_pct, False, False)
        self.available = True
        self._t0 = time.monotonic()

    async def refresh(self) -> Battery:
        drained = int((time.monotonic() - self._t0) / 120)
        self.battery.percent = max(0, 78 - drained)
        return self.battery

    async def poll(self, interval: float = 30.0) -> None:
        while True:
            await self.refresh()
            await asyncio.sleep(interval)

    async def listen_buttons(self, on_button: Callable[[str], None]) -> None:
        await asyncio.Event().wait()

    async def rtc_to_system(self) -> bool:
        return True

    async def system_to_rtc(self) -> bool:
        return True

    def stop(self) -> None:
        pass


class LoopbackLink:
    """Stands in for the GATT link in simulate mode: records what would be notified."""

    def __init__(self, on_command, hello) -> None:
        self.on_command = on_command
        self.hello = hello
        self.subscribed = True
        self.sent: List[dict] = []
        self.mtu = 185

    def send(self, msg: dict, log_=None) -> bool:
        self.sent.append(msg)
        if len(self.sent) > 5000:
            del self.sent[:1000]
        return True

    def phone_command(self, cmd: dict) -> None:
        from .protocol import validate_command
        self.on_command(validate_command(cmd))
