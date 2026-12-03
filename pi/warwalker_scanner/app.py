"""Wires radios, GPS, compass, battery, buttons, session, GATT link and e-ink with asyncio."""

import asyncio
import json
import logging
import os
import signal
import subprocess
import time
from collections import deque
from typing import Any, Awaitable, Callable, Deque, Dict, List, Optional, Tuple

from . import __version__
from .clock import ClockKeeper
from .compass import Compass, resolve_heading
from .config import Config
from .display import Display, PngDisplay
from .gps import GpsState
from .model import ScreenModel, SkySat
from .nav import PAGES, PageController, RouteTracker
from .pages import render, render_splash, render_summary
from .session import Fix, SessionManager
from .wifi import WifiBss, WifiScanner

log = logging.getLogger(__name__)

MENU_ITEMS = ["Flip screen", "Calibrate", "End session", "Shut down", "Close"]
ZOOMS = [1.25, 2.5, 5.0, 10.0]  # map metres per pixel
PHONE_STATS_TTL = 15.0           # seconds a phone `stats` stays authoritative
RECENT_NETS_S = 90.0             # map shows networks found in the last this many seconds
MAX_STREET_LINES = 4000          # cap on scanned + fresh polylines kept from `streets`


class App:
    def __init__(self, cfg: Config, *, wifi_scanners: List[WifiScanner], ble_scanner, gps_state: GpsState,
                 gps_client, compass: Compass, pisugar, display: Display, buttons=None,
                 link_factory=None, simulate: bool = False, profile: str = "full",
                 model_slug: str = "pi-zero-2w") -> None:
        self.cfg = cfg
        self.simulate = simulate
        self.profile = profile          # "full" | "lite" (hardware.py)
        self.model_slug = model_slug
        self.wifi_scanners = wifi_scanners
        self.ble_scanner = ble_scanner
        self.gps = gps_state
        self.gps_client = gps_client
        self.compass = compass
        self.pisugar = pisugar
        self.display = display
        self.buttons = buttons
        os.makedirs(cfg.data_dir, exist_ok=True)
        # only a PiSugar has an RTC (battery.py); a UPS-Lite or no battery leaves NTP / GPS / phone
        self.rtc = pisugar if pisugar is not None and getattr(pisugar, "has_rtc", True) else None
        self.clock = ClockKeeper(gps_state, self.rtc, enabled=cfg.set_clock, simulate=simulate)
        self.clock.on_set = self._on_clock_set
        self.sessions = SessionManager(cfg.data_dir, now_ms=self.clock.now_ms, clock_ok=self.clock.clock_ok)
        self.route = RouteTracker()
        ui_state = os.path.join(cfg.data_dir, "ui-state.json")
        self.pages = PageController(ui_state)
        if profile == "lite" and not os.path.exists(ui_state):
            # no compass / GPS and usually no buttons: start on the trip computer
            # (network counts + the phone's distance / pace), not on a dead compass
            self.pages.page = "trip"
        self.settings = self._load_settings()
        self.streets: Dict[str, list] = {"scanned": [], "fresh": []}
        self.phone_stats: Dict[str, Any] = {}
        self.phone_stats_at = 0.0
        self.track: List = []
        self.moving_s = 0.0
        self.heading: Optional[float] = None
        self.heading_src = "none"
        self.last_results: Dict[str, List[WifiBss]] = {}
        self.recent_nets: Deque[Tuple[float, Tuple[float, float], bool]] = deque(maxlen=40)
        self.menu_open = False
        self.menu_index = 0
        self.zoom_index = 1
        self._idle_seq = 0
        self._redraw = asyncio.Event()
        self._urgent = False
        self._stopping = asyncio.Event()
        self.poweroff_requested = False
        self.restarts: Dict[str, int] = {}
        self.link = link_factory(self.handle_command, self.hello) if link_factory else None
        if self.link is not None and hasattr(self.link, "current_log"):
            self.link.current_log = self._current_log

    def _current_log(self):
        s = self.sessions.current
        return s.events if s is not None else None

    # ------------------------------------------------------------- settings
    @property
    def settings_path(self) -> str:
        return os.path.join(self.cfg.data_dir, "settings.json")

    def _load_settings(self) -> Dict[str, Any]:
        s = {"flip": self.cfg.flip, "fields": list(self.cfg.fields), "bands": dict(self.cfg.bands),
             "units": self.cfg.units}
        try:
            with open(self.settings_path) as f:
                s.update({k: v for k, v in json.load(f).items() if k in s})
        except (OSError, ValueError):
            pass
        return s

    def _save_settings(self) -> None:
        tmp = self.settings_path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(self.settings, f)
        os.replace(tmp, self.settings_path)

    # ------------------------------------------------------------- protocol
    @property
    def lite(self) -> bool:
        return self.profile == "lite"

    @property
    def adapter_ok(self) -> bool:
        return any(s.ok for s in self.wifi_scanners if s.iface != "wlan0")

    def hello(self) -> Dict[str, Any]:
        bands = ["2.4"]
        if not self.lite and (self.adapter_ok or self.simulate):
            bands += ["5", "6"]
        bands.append("ble")
        s = self.sessions.current
        h: Dict[str, Any] = {
            "t": "hello", "seq": 0, "proto": 1, "fw": __version__, "model": self.model_slug,
            "bands": bands, "gps": bool(self.gps_client is not None and getattr(self.gps_client, "connected", True)),
            "compass": self.compass.present, "session": s.name if s else None}
        if self.simulate:
            # fake GPS + invented networks: phones must never upload this run to WiGLE
            h["sim"] = True
        return h

    def next_seq(self) -> int:
        s = self.sessions.current
        if s is not None:
            return s.next_seq()
        self._idle_seq += 1
        return self._idle_seq

    def emit(self, ev: Optional[Dict[str, Any]]) -> None:
        if ev is None or self.link is None:
            return
        if ev.get("t") == "ended" and self.sessions.last_ended is not None:
            # logged in the session that just ended, not the current one
            self.link.send(ev, log_=self.sessions.last_ended.events)
        else:
            self.link.send(ev)

    def phone_position(self) -> Optional[Tuple[float, float, Optional[float]]]:
        """(lat, lon, acc) from a fresh phone `stats` that carries the optional
        lat / lon (pi/README.md, "Phone link extensions"), else None. Display and
        route only: logged rows never take it (the phone geotags those itself)."""
        if time.monotonic() - self.phone_stats_at >= PHONE_STATS_TTL:
            return None
        ps = self.phone_stats
        lat, lon = ps.get("lat"), ps.get("lon")
        if not isinstance(lat, (int, float)) or not isinstance(lon, (int, float)) \
                or isinstance(lat, bool) or isinstance(lon, bool):
            return None
        if not (-90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0):
            return None
        acc = ps.get("acc")
        return float(lat), float(lon), float(acc) if isinstance(acc, (int, float)) else None

    def display_position(self) -> Optional[Tuple[float, float]]:
        """Our GPS fix, else the phone's position (lite scanners have no GPS)."""
        g = self.gps
        if g.has_fix:
            return (g.lat, g.lon)
        pp = self.phone_position()
        return (pp[0], pp[1]) if pp else None

    def fix(self) -> Fix:
        g = self.gps
        if not g.has_fix:
            return Fix()
        return Fix(round(g.lat, 7), round(g.lon, 7),
                   None if g.alt is None else round(g.alt, 1), None if g.acc is None else round(g.acc, 1))

    def status_event(self) -> Dict[str, Any]:
        s = self.sessions.current
        counts = s.counts if s else {"2.4": 0, "5": 0, "6": 0, "ble": 0}
        bat = self.pisugar.battery if self.pisugar else None
        return {"t": "status", "seq": self.next_seq(), "ts": int(time.time() * 1000),
                "bat": bat.percent if bat else None, "charging": bool(bat and bat.charging),
                "gps": self.gps.to_status(),
                "heading": None if self.heading is None else round(self.heading, 1),
                "radios": counts, "adapter": self.adapter_ok, "rows": s.rows if s else 0,
                "session": s.name if s else None, "page": self.pages.page}

    def handle_command(self, cmd: Dict[str, Any]) -> None:
        c = cmd["cmd"]
        log.info("phone: %s", c)
        if c == "start":
            before = self.sessions.current
            ended, now = self.sessions.start(cmd.get("session"))
            self.emit(ended)
            if now is not before:  # a re-sent start for the running session keeps the trip
                self._reset_trip()
            # Confirm right away (also for a re-sent start): the phone holds rows
            # until a status names its session (docs/protocol/NOTES.md).
            if self.link is not None and getattr(self.link, "subscribed", False):
                self.emit(self.status_event())
        elif c == "stop":
            self.emit(self.sessions.stop())
        elif c == "replay":
            s = self.sessions.current
            if s is not None:
                if hasattr(self.link, "replay"):
                    # paged from the event log by the GATT pump, never all in memory
                    self.link.replay(s.events, cmd["from"], s.seq)
                else:
                    for ev in s.replay(cmd["from"]):
                        self.emit(ev)
        elif c == "route":
            self.route.set_route(cmd["name"], cmd["points"], cmd["turns"])
        elif c == "streets":
            if cmd.get("append"):
                for k in ("scanned", "fresh"):
                    self.streets[k] = (self.streets.get(k, []) + cmd.get(k, []))[-MAX_STREET_LINES:]
            else:
                self.streets = {"scanned": cmd.get("scanned", [])[-MAX_STREET_LINES:],
                                "fresh": cmd.get("fresh", [])[-MAX_STREET_LINES:]}
        elif c == "stats":
            self.phone_stats = {k: v for k, v in cmd.items() if k != "cmd"}
            self.phone_stats_at = time.monotonic()
        elif c == "settings":
            for k in ("flip", "fields", "bands", "units"):
                if k in cmd:
                    self.settings[k] = cmd[k]
            self._save_settings()
        elif c == "time":
            asyncio.ensure_future(self.clock.set_from_phone(cmd["ts"]))
        self.request_redraw()

    def _on_clock_set(self, source: str) -> None:
        if self.sessions.fix_provisional_name():
            self.request_redraw()

    # ------------------------------------------------------------- radios
    def on_wifi(self, iface: str, results: List[WifiBss]) -> None:
        self.last_results[iface] = results
        s = self.sessions.current
        if s is None:
            return
        fix = self.fix()
        where = self.display_position()
        bands = self.settings.get("bands", {})
        for b in results:
            if not bands.get(b.band, True):
                continue
            known = len(s.seen.get(b.band, ()))
            ev = s.observe_wifi(b.bssid, b.ssid, b.auth, b.freq, b.channel, b.rssi, b.band, fix)
            if ev is not None and where is not None:
                self.recent_nets.append((time.monotonic(), where, len(s.seen.get(b.band, ())) > known))
            self.emit(ev)

    def on_ble(self, dev) -> None:
        s = self.sessions.current
        if s is None or not self.settings.get("bands", {}).get("ble", True):
            return
        self.emit(s.observe_ble(dev.mac, dev.name, dev.rssi, dev.mfr, self.fix()))

    def last_scan_counts(self) -> Dict[str, int]:
        seen: Dict[str, set] = {"2.4": set(), "5": set(), "6": set()}
        for results in self.last_results.values():
            for b in results:
                seen.setdefault(b.band, set()).add(b.bssid)
        out = {k: len(v) for k, v in seen.items()}
        out["ble"] = getattr(self.ble_scanner, "last_count", 0) if self.ble_scanner else 0
        return out

    # ------------------------------------------------------------- buttons
    def on_button(self, name: str) -> None:
        """prev / next (GPIO), tap / double / long (PiSugar)."""
        log.debug("button %s", name)
        if self.compass.calibrating:
            if name == "long":
                self.compass.finish_calibration()
            self.request_redraw(urgent=True)
            return
        if self.menu_open:
            if name == "prev":
                self.menu_index = (self.menu_index - 1) % len(MENU_ITEMS)
            elif name == "next":
                self.menu_index = (self.menu_index + 1) % len(MENU_ITEMS)
            elif name == "tap":
                self._menu_select(MENU_ITEMS[self.menu_index])
            elif name == "long":
                self.menu_open = False
        elif name == "next":
            self.pages.next()
        elif name == "prev":
            self.pages.prev()
        elif name == "tap":
            s = self.sessions.current
            if s is not None:
                self.emit(s.mark(self.fix()))
        elif name == "double":
            if self.pages.page == "map":
                self.zoom_index = (self.zoom_index + 1) % len(ZOOMS)
        elif name == "long":
            self.menu_open, self.menu_index = True, 0
        self.request_redraw(urgent=True)

    def _menu_select(self, item: str) -> None:
        self.menu_open = False
        if item == "Flip screen":
            self.settings["flip"] = not self.settings.get("flip", False)
            self._save_settings()
        elif item == "Calibrate":
            if self.compass.present:
                self.compass.start_calibration()
        elif item == "End session":
            if self.sessions.current is not None:
                self.emit(self.sessions.stop())
            else:
                self.sessions.start()
                self._reset_trip()
        elif item == "Shut down":
            self.poweroff_requested = not self.simulate
            self._stopping.set()

    # ------------------------------------------------------------- model
    def _reset_trip(self) -> None:
        self.track = []
        self.moving_s = 0.0

    def request_redraw(self, urgent: bool = False) -> None:
        self._urgent = self._urgent or urgent
        self._redraw.set()

    def tick_motion(self, dt: float) -> None:
        g = self.gps
        p = self.display_position()
        if p is not None:
            s = self.sessions.current
            if s is not None:
                if g.has_fix:
                    s.track(Fix(g.lat, g.lon))
                if not self.track or _dist(self.track[-1], p) >= 5.0:
                    self.track.append(p)
                    if len(self.track) > 3000:
                        self.track = self.track[::2]
                if (g.speed or 0) > 0.5:
                    self.moving_s += dt
            if self.route.update(p):
                self.request_redraw(urgent=True)
        ch = self.compass.heading if self.compass.present else None
        self.heading, self.heading_src = resolve_heading(ch, self.compass.cal.valid, g.course, g.speed,
                                                         self.heading)
        pos = p
        before = self.pages.page
        self.pages.on_route_progress(self.route.index if self.route.next_turn else None,
                                     self.route.distance_to_turn(pos))
        if self.pages.page != before:
            self.request_redraw(urgent=True)

    def model(self) -> ScreenModel:
        g = self.gps
        s = self.sessions.current
        bat = self.pisugar.battery if self.pisugar else None
        pos = self.display_position()
        m = ScreenModel(clock=time.strftime("%H:%M"), battery=bat.percent if bat else None,
                        charging=bool(bat and bat.charging), fix=g.fix, lat=g.lat, lon=g.lon, alt=g.alt,
                        acc=g.acc, speed=g.speed, sats_used=g.sats_used,
                        sats=[SkySat(x.az, x.el, x.used, x.prn) for x in g.sats],
                        heading=self.heading, heading_src=self.heading_src)
        m.last_pos = pos or (self.track[-1] if self.track else None)
        m.lite = self.lite
        m.battery_shown = self.pisugar is not None
        pp = None if g.has_fix else self.phone_position()
        if pp is not None:
            m.phone_pos, m.phone_acc = (pp[0], pp[1]), pp[2]
        m.route_points = list(self.route.points)
        t = self.route.next_turn
        if t is not None:
            m.turn_dir, m.turn_street, m.turn_pos = t.dir, t.street, (t.lat, t.lon)
            m.dist_to_turn = self.route.distance_to_turn(pos)
            m.bearing_to_turn = self.route.bearing_to_turn(pos)
        m.scanned = [[tuple(p) for p in line] for line in self.streets.get("scanned", [])]
        m.fresh = [[tuple(p) for p in line] for line in self.streets.get("fresh", [])]
        m.track = list(self.track)
        cutoff = time.monotonic() - RECENT_NETS_S
        m.recent_nets = [(ll, new) for t, ll, new in self.recent_nets if t >= cutoff]
        m.map_m_per_px = ZOOMS[self.zoom_index]
        if s is not None:
            m.counts = s.counts
            m.rows = s.rows
        m.last_scan = self.last_scan_counts()
        phone_fresh = time.monotonic() - self.phone_stats_at < PHONE_STATS_TTL
        ps = self.phone_stats if phone_fresh else {}
        m.dist_m = float(ps["dist"]) if ps.get("dist") is not None else (s.dist_m if s else 0.0)
        m.moving_s = float(ps["moving"]) if ps.get("moving") is not None else self.moving_s
        if ps.get("pace") is not None:
            m.pace_s_per_km = float(ps["pace"])
        elif m.dist_m > 50:
            m.pace_s_per_km = m.moving_s / (m.dist_m / 1000.0)
        m.hr = int(ps["hr"]) if ps.get("hr") is not None else None
        m.new_nets = int(ps["newNets"]) if ps.get("newNets") is not None else None
        m.fresh_pct = float(ps["fresh"]) if ps.get("fresh") is not None else None
        m.fields = list(self.settings.get("fields") or m.fields)
        m.units = self.settings.get("units", "km")
        m.adapter_ok = self.adapter_ok
        m.phone = bool(self.link is not None and getattr(self.link, "subscribed", False) and
                       (not self.simulate or phone_fresh))
        m.log_ok = s is not None and not s.csv._f.closed
        m.scanning = s is not None
        if self.menu_open:
            m.menu, m.menu_index = list(MENU_ITEMS), self.menu_index
        if self.compass.calibrating:
            m.calibrating_s = max(0, int(self.compass.calibrating_until - time.monotonic()))
        m.flip = bool(self.settings.get("flip", False))
        return m

    def show_splash(self) -> None:
        """Boot splash (full refresh). The first real page then gets a full refresh too,
        so the splash leaves no ghost behind."""
        if isinstance(self.display, PngDisplay):
            self.display.page = "splash"
        try:
            self.display.show(render_splash(__version__, bool(self.settings.get("flip"))), urgent=True)
            self.display.policy.last_full = None
        except Exception:
            log.exception("splash failed")

    def compose(self):
        img = render(self.model(), self.pages.page)
        if isinstance(self.display, PngDisplay):
            self.display.page = "menu" if self.menu_open else self.pages.page
        urgent, self._urgent = self._urgent, False
        return img, urgent

    def render_now(self) -> None:
        img, urgent = self.compose()
        self.display.show(img, urgent=urgent)

    # ------------------------------------------------------------- loops
    async def _status_loop(self) -> None:
        while True:
            await asyncio.sleep(2.0)
            if self.link is not None and getattr(self.link, "subscribed", False):
                self.emit(self.status_event())
            s = self.sessions.current
            if s is not None:
                s.flush()
                if s.provisional:  # clock fixed by NTP / RTC / GPS / phone since boot
                    self.sessions.fix_provisional_name()

    async def _motion_loop(self) -> None:
        last = time.monotonic()
        while True:
            await asyncio.sleep(0.2)
            now = time.monotonic()
            if self.compass.present:
                self.compass.poll()
            self.tick_motion(now - last)
            last = now

    async def _display_loop(self) -> None:
        while True:
            try:
                await asyncio.wait_for(self._redraw.wait(), timeout=self.cfg.partial_every)
            except asyncio.TimeoutError:
                pass
            self._redraw.clear()
            try:
                # compose on the loop (reads app state), push in a worker thread
                img, urgent = self.compose()
                await self.display.show_async(img, urgent=urgent)
            except Exception:
                log.exception("render failed")
            await asyncio.sleep(0.3)  # debounce bursts of button presses

    async def _supervise(self, name: str, factory: Callable[[], Awaitable[Any]]) -> None:
        """Run factory() and start it again (with backoff) whenever it raises.
        A clean return means the task chose to stop (e.g. bleak not installed)."""
        backoff = 1.0
        while True:
            started = time.monotonic()
            try:
                await factory()
                log.info("task %s finished", name)
                return
            except asyncio.CancelledError:
                raise
            except Exception:
                self.restarts[name] = self.restarts.get(name, 0) + 1
                if time.monotonic() - started > 60.0:
                    backoff = 1.0  # it ran fine for a while: start over quickly
                log.exception("task %s crashed (restart #%d in %.0f s)", name, self.restarts[name], backoff)
            await asyncio.sleep(backoff)
            backoff = min(60.0, backoff * 2)

    def _task(self, name: str, factory: Callable[[], Awaitable[Any]]) -> "asyncio.Future":
        t = asyncio.ensure_future(self._supervise(name, factory))

        def done(f: "asyncio.Future", name=name) -> None:
            if not f.cancelled() and f.exception() is not None:
                log.error("supervisor for %s died", name, exc_info=f.exception())
        t.add_done_callback(done)
        return t

    async def run(self, duration: Optional[float] = None, extra: Optional[List] = None) -> None:
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                loop.add_signal_handler(sig, self._stopping.set)
            except (NotImplementedError, RuntimeError):
                pass
        if self.rtc is not None and not self.simulate:
            try:
                await self.clock.at_boot()
            except Exception:
                log.exception("clock at boot")
        self.show_splash()
        self.sessions.start()  # log even without the phone
        tasks = [
            self._task("status", self._status_loop),
            self._task("motion", self._motion_loop),
            self._task("display", self._display_loop),
            self._task("clock", self.clock.run),
        ]
        for s in self.wifi_scanners:
            tasks.append(self._task("wifi-" + s.iface, lambda s=s: s.run(self.on_wifi)))
        if self.ble_scanner is not None:
            tasks.append(self._task("ble", lambda: self.ble_scanner.run(self.on_ble)))
        if self.gps_client is not None:
            tasks.append(self._task("gps", self.gps_client.run))
        if self.pisugar is not None:
            tasks.append(self._task("battery", self.pisugar.poll))
            if getattr(self.pisugar, "has_buttons", True):
                tasks.append(self._task("pisugar-buttons", lambda: self.pisugar.listen_buttons(self.on_button)))
        if self.buttons is not None:
            if hasattr(self.buttons, "start"):
                self.buttons.start(loop, self.on_button)
            else:
                tasks.append(self._task("buttons", lambda: self.buttons.run(self.on_button)))
        if self.link is not None and hasattr(self.link, "server"):
            tasks.append(self._task("gatt", self.link.server.run))
        for c in extra or []:
            tasks.append(asyncio.ensure_future(c))
        self.request_redraw(urgent=True)
        try:
            if duration:
                await asyncio.wait_for(self._stopping.wait(), timeout=duration)
            else:
                await self._stopping.wait()
        except asyncio.TimeoutError:
            pass
        finally:
            await self.shutdown(tasks)

    async def shutdown(self, tasks) -> None:
        log.info("shutting down")
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        self.emit(self.sessions.stop())
        try:
            self.display.final(render_summary(self.sessions.last_summary(), bool(self.settings.get("flip"))))
        except Exception:
            log.exception("final screen failed")
        if self.buttons is not None and hasattr(self.buttons, "close"):
            self.buttons.close()
        if self.poweroff_requested:
            subprocess.run(["systemctl", "poweroff"], check=False)


def _dist(a, b) -> float:
    from .geo import haversine_m
    return haversine_m(a, b)
