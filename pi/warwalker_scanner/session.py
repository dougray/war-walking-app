"""Session lifecycle: WigleWifi CSV + event log (for replay) + unique counts per band.

* A session starts on its own at boot so a walk without the phone still logs.
* The phone's `start` rolls over to a new session with the phone's name.
* `stop` ends it (an `ended` event is logged and emitted).

Every event of a session gets a `seq` (1, 2, 3, ... per boot+session; the
`hello` object is always seq 0) and wifi/ble/mark/ended events are appended to
`<session>.events.jsonl`. `replay` with `from=N` resends every logged event
with seq > N (the phone sends the last seq it already has). `status` events
are numbered but not logged: they are a live snapshot, replaying them is noise.
"""

import json
import logging
import os
import re
import time
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, Iterator, List, Optional, Tuple

from .csvlog import BLE_AUTH, WigleCsvWriter
from .geo import haversine_m

log = logging.getLogger(__name__)

LOGGED_TYPES = ("wifi", "ble", "mark", "ended")
BANDS = ("2.4", "5", "6", "ble")
_SAFE = re.compile(r"[^A-Za-z0-9._-]")


def session_name_now(ts: Optional[float] = None) -> str:
    return time.strftime("%Y-%m-%dT%H-%M-%S", time.localtime(ts if ts is not None else time.time()))


def safe_name(name: str) -> str:
    name = _SAFE.sub("-", name.strip())[:64].strip(".-")
    return name or session_name_now()


class EventLog:
    """Append-only JSONL file of events; replays by seq."""

    def __init__(self, path: str) -> None:
        self.path = path
        self._f = open(path, "a", encoding="utf-8")

    def append(self, event: Dict[str, Any]) -> None:
        self._f.write(json.dumps(event, separators=(",", ":"), ensure_ascii=False) + "\n")

    def flush(self) -> None:
        self._f.flush()

    def flush_if_open(self) -> None:
        if not self._f.closed:
            self._f.flush()

    def since(self, seq: int) -> Iterator[Dict[str, Any]]:
        self.flush_if_open()
        with open(self.path, encoding="utf-8") as f:
            for line in f:
                try:
                    ev = json.loads(line)
                except ValueError:
                    continue  # torn last line after a power cut
                if isinstance(ev, dict) and ev.get("seq", -1) > seq:
                    yield ev

    def read_page(self, offset: int, after_seq: int, upto_seq: int,
                  limit: int) -> Tuple[List[Dict[str, Any]], int, bool]:
        """Read logged events with after_seq < seq <= upto_seq, starting at byte `offset`.

        Returns (events, new_offset, done). Reads at most `limit` events and only
        complete lines (a line still being written is left for the next call).
        `done` is True at end of file or once an event past `upto_seq` shows up.
        Used by the GATT link to replay a session lazily, a page at a time.
        """
        self.flush_if_open()
        out: List[Dict[str, Any]] = []
        try:
            f = open(self.path, "rb")
        except OSError:
            return out, offset, True
        with f:
            f.seek(offset)
            while len(out) < limit:
                line = f.readline()
                if not line:
                    return out, offset, True
                if not line.endswith(b"\n"):
                    return out, offset, True  # torn / in-progress last line
                offset += len(line)
                try:
                    ev = json.loads(line.decode("utf-8"))
                except ValueError:
                    continue
                if not isinstance(ev, dict):
                    continue
                seq = ev.get("seq", -1)
                if not isinstance(seq, int) or seq <= after_seq:
                    continue
                if seq > upto_seq:
                    return out, offset, True
                out.append(ev)
        return out, offset, False

    def last_seq(self) -> int:
        last = 0
        for ev in self.since(-1):
            last = max(last, int(ev.get("seq", 0)))
        return last

    def close(self) -> None:
        if not self._f.closed:
            self._f.flush()
            self._f.close()


@dataclass
class Fix:
    lat: Optional[float] = None
    lon: Optional[float] = None
    alt: Optional[float] = None
    acc: Optional[float] = None

    @property
    def valid(self) -> bool:
        return self.lat is not None and self.lon is not None


@dataclass
class _Seen:
    best_rssi: int
    lat: Optional[float]
    lon: Optional[float]
    ts: int


@dataclass
class SessionSummary:
    session: str
    started: int
    ended: Optional[int]
    rows: int
    counts: Dict[str, int]
    dist_m: float
    file: str

    def to_dict(self) -> Dict[str, Any]:
        return self.__dict__.copy()


class Session:
    """One logging session. Not thread safe; driven from the asyncio loop."""

    # A network already logged this session gets another row only when we have
    # moved this far since its last row, or it got this much stronger. That keeps
    # the multiple observations WiGLE uses for trilateration without writing
    # (and sending over BLE) every beacon of every scan.
    REOBSERVE_M = 25.0
    REOBSERVE_DB = 6

    def __init__(self, data_dir: str, name: str, now_ms: Callable[[], int]) -> None:
        self.name = safe_name(name)
        self.now_ms = now_ms
        self.started = now_ms()
        self.started_mono = time.monotonic()
        self.ended: Optional[int] = None
        os.makedirs(data_dir, exist_ok=True)
        self.data_dir = data_dir
        self.csv_name = "WigleWifi_%s.csv" % self.name
        self.csv_path = os.path.join(data_dir, self.csv_name)
        self.csv = WigleCsvWriter(self.csv_path)
        self.events = EventLog(os.path.join(data_dir, "%s.events.jsonl" % self.name))
        self.provisional = False  # named while the clock was not yet trustworthy
        self.seq = self.events.last_seq()  # resume numbering if the name is reused
        self.seen: Dict[str, Dict[str, _Seen]] = {b: {} for b in BANDS}
        self.dist_m = 0.0
        self._last_pos: Optional[Tuple[float, float]] = None

    # -- counts ----------------------------------------------------------
    @property
    def counts(self) -> Dict[str, int]:
        return {b: len(self.seen[b]) for b in BANDS}

    @property
    def rows(self) -> int:
        return self.csv.rows

    def next_seq(self) -> int:
        self.seq += 1
        return self.seq

    def track(self, fix: Fix) -> None:
        if not fix.valid:
            return
        p = (fix.lat, fix.lon)
        if self._last_pos is not None:
            d = haversine_m(self._last_pos, p)
            if d < 2.0:  # GPS jitter while standing still
                return
            if d < 200.0:  # ignore jumps (re-acquired fix)
                self.dist_m += d
        self._last_pos = p

    # -- observations -----------------------------------------------------
    def _should_log(self, band: str, key: str, rssi: int, fix: Fix, ts: int) -> bool:
        prev = self.seen[band].get(key)
        if prev is None:
            self.seen[band][key] = _Seen(rssi, fix.lat, fix.lon, ts)
            return True
        moved = (fix.valid and prev.lat is not None
                 and haversine_m((prev.lat, prev.lon), (fix.lat, fix.lon)) >= self.REOBSERVE_M)
        gained_fix = fix.valid and prev.lat is None
        stronger = rssi >= prev.best_rssi + self.REOBSERVE_DB
        if moved or gained_fix or stronger:
            prev.best_rssi = max(prev.best_rssi, rssi)
            if fix.valid:
                prev.lat, prev.lon = fix.lat, fix.lon
            prev.ts = ts
            return True
        return False

    def observe_wifi(self, bssid: str, ssid: str, auth: str, freq: int, channel: int,
                     rssi: int, band: str, fix: Fix) -> Optional[Dict[str, Any]]:
        ts = self.now_ms()
        if not self._should_log(band, bssid, rssi, fix, ts):
            return None
        ev = {"t": "wifi", "seq": self.next_seq(), "ts": ts, "bssid": bssid, "ssid": ssid,
              "auth": auth, "freq": freq, "ch": channel, "rssi": rssi,
              "lat": fix.lat, "lon": fix.lon, "alt": fix.alt, "acc": fix.acc}
        self.csv.write(bssid, ssid, auth, ts, channel, rssi, fix.lat, fix.lon, fix.alt, fix.acc, "WIFI",
                       freq=freq)
        self.events.append(ev)
        return ev

    def observe_ble(self, mac: str, name: str, rssi: int, mfr: Optional[int],
                    fix: Fix) -> Optional[Dict[str, Any]]:
        ts = self.now_ms()
        if not self._should_log("ble", mac, rssi, fix, ts):
            return None
        ev = {"t": "ble", "seq": self.next_seq(), "ts": ts, "mac": mac, "name": name or "",
              "rssi": rssi, "mfr": mfr, "lat": fix.lat, "lon": fix.lon, "alt": fix.alt, "acc": fix.acc}
        # docs/protocol/wigle-csv.md: AuthMode "Misc [LE]", Channel/Frequency empty, MfgrId = company id.
        self.csv.write(mac, name or "", BLE_AUTH, ts, None, rssi, fix.lat, fix.lon, fix.alt, fix.acc, "BLE",
                       mfr=mfr)
        self.events.append(ev)
        return ev

    def mark(self, fix: Fix) -> Dict[str, Any]:
        ev = {"t": "mark", "seq": self.next_seq(), "ts": self.now_ms(), "lat": fix.lat, "lon": fix.lon}
        self.events.append(ev)
        self.events.flush()
        return ev

    def end(self) -> Dict[str, Any]:
        self.ended = self.now_ms()
        ev = {"t": "ended", "seq": self.next_seq(), "session": self.name, "rows": self.rows,
              "file": self.csv_name}
        self.events.append(ev)
        self.close()
        return ev

    def flush(self) -> None:
        self.csv.flush()
        self.events.flush()

    def close(self) -> None:
        self.csv.close()
        self.events.close()

    def rename(self, name: str) -> bool:
        """Rename the session's files (both stay open; POSIX rename keeps the fds)."""
        new = safe_name(name)
        if new == self.name:
            return True
        csv_name = "WigleWifi_%s.csv" % new
        csv_path = os.path.join(self.data_dir, csv_name)
        ev_path = os.path.join(self.data_dir, "%s.events.jsonl" % new)
        if os.path.exists(csv_path) or os.path.exists(ev_path):
            return False
        try:
            os.rename(self.csv_path, csv_path)
            os.rename(self.events.path, ev_path)
        except OSError as e:
            log.warning("could not rename session %s: %s", self.name, e)
            return False
        log.info("session %s renamed to %s", self.name, new)
        self.name, self.csv_name, self.csv_path = new, csv_name, csv_path
        self.csv.path = csv_path
        self.events.path = ev_path
        self.provisional = False
        return True

    def replay(self, from_seq: int) -> Iterator[Dict[str, Any]]:
        return self.events.since(from_seq)

    def summary(self) -> SessionSummary:
        return SessionSummary(self.name, self.started, self.ended, self.rows, self.counts,
                              round(self.dist_m, 1), self.csv_name)


class SessionManager:
    """Owns the current session, rolls over on `start`, writes last-run.json."""

    def __init__(self, data_dir: str, now_ms: Optional[Callable[[], int]] = None,
                 clock_ok: Optional[Callable[[], bool]] = None) -> None:
        self.data_dir = data_dir
        self.now_ms = now_ms or (lambda: int(time.time() * 1000))
        # False while the system clock is still 1970 / the RTC's 2000 (no NTP, RTC, GPS
        # or phone time yet); the boot session then gets a provisional name that
        # fix_provisional_name() replaces once the clock is right.
        self.clock_ok = clock_ok or (lambda: True)
        self.current: Optional[Session] = None
        self.last_ended: Optional[Session] = None  # holds the log an `ended` event lives in
        os.makedirs(data_dir, exist_ok=True)

    @property
    def summary_path(self) -> str:
        return os.path.join(self.data_dir, "last-run.json")

    def start(self, name: Optional[str] = None) -> Tuple[Optional[Dict[str, Any]], Session]:
        """Start a session; returns (ended event of the previous session or None, new session)."""
        ended = None
        if self.current is not None:
            if name and safe_name(name) == self.current.name:
                return None, self.current  # phone re-sent start for the running session
            ended = self.stop()
        provisional = not name and not self.clock_ok()
        if provisional:
            name = "unsynced-" + os.urandom(3).hex()
        self.current = Session(self.data_dir, name or session_name_now(self.now_ms() / 1000.0), self.now_ms)
        self.current.provisional = provisional
        log.info("session %s started -> %s", self.current.name, self.current.csv_path)
        return ended, self.current

    def stop(self) -> Optional[Dict[str, Any]]:
        if self.current is None:
            return None
        s = self.current
        ev = s.end()
        self.write_summary(s.summary())
        self.current = None
        self.last_ended = s
        log.info("session %s ended, %d rows", s.name, s.rows)
        return ev

    def fix_provisional_name(self) -> bool:
        """Clock is now right: give a provisionally named session its real
        start-time name and start time."""
        s = self.current
        if s is None or not s.provisional or not self.clock_ok():
            return False
        started_ms = self.now_ms() - int((time.monotonic() - s.started_mono) * 1000)
        if s.rename(session_name_now(started_ms / 1000.0)):
            s.started = started_ms
            return True
        return False

    def write_summary(self, summary: SessionSummary) -> None:
        tmp = self.summary_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(summary.to_dict(), f)
        os.replace(tmp, self.summary_path)

    def last_summary(self) -> Optional[Dict[str, Any]]:
        try:
            with open(self.summary_path, encoding="utf-8") as f:
                return json.load(f)
        except (OSError, ValueError):
            return None
