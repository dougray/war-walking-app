"""Regenerates the shared protocol fixtures from the Pi reference implementation.

Run from the repo root with the Pi's virtualenv:

    python docs/protocol/fixtures/generate.py

Everything on the wire is produced by pi/warwalker_scanner itself: rows, marks
and `ended` come from a real `Session`; `hello`, `status`, rollover and replay
come from a real `App` driven through its simulate-mode loopback link; every
line is encoded with `protocol.encode` and chunked with `protocol.chunk`.
Time is frozen so the output is byte-for-byte reproducible. See README.md.
"""

import asyncio
import json
import os
import shutil
import sys
import tempfile
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "pi"))

from warwalker_scanner import protocol  # noqa: E402
from warwalker_scanner.session import Fix, Session  # noqa: E402

T0 = 1793975400000  # 2026-11-06 14:30:00 UTC
CAP = 64 * 1024     # max line length (bytes, without the newline)


class Clock:
    def __init__(self, start=T0, step=250):
        self.t = start
        self.step = step

    def __call__(self):
        self.t += self.step
        return self.t


def write_jsonl(name, msgs, header=None):
    path = os.path.join(HERE, name)
    with open(path, "wb") as f:
        for m in msgs:
            f.write(protocol.encode(m))
    return path


def fix_here(i=0):
    return Fix(round(30.2672 + i * 0.0001, 7), round(-97.7431 - i * 0.0001, 7), 151.2, 4.5)


def make_session(tmp, name, clock):
    s = Session(tmp, name, clock)
    s.REOBSERVE_M = 0  # every observation logs (fixtures want rows, not throttling)
    s.REOBSERVE_DB = -999
    return s


def make_app(tmp, clock):
    from warwalker_scanner.__main__ import build_sim
    from warwalker_scanner.app import App
    from warwalker_scanner.config import Config

    cfg = Config(data_dir=tmp, png_dir=os.path.join(tmp, "png"))
    _world, deps = build_sim(cfg, 1.0)
    app = App(cfg, simulate=True, **deps)
    # The fixtures show a hardware scanner's hello: drop the simulate-mode "sim" flag.
    sim_hello = app.hello
    app.hello = lambda: {k: v for k, v in sim_hello().items() if k != "sim"}
    app.clock.now_ms = clock
    deps["gps_client"].cold_start_s = 0
    deps["gps_client"].tick()
    return app


def events_fixture(tmp):
    """events.jsonl: one of every event type, plus edge cases."""
    clock = Clock()
    app = make_app(os.path.join(tmp, "app"), clock)
    app.sessions.start("2026-11-06T08-15-02")
    out = [app.hello()]
    s = app.sessions.current
    s.REOBSERVE_M = 0
    s.REOBSERVE_DB = -999
    f = fix_here()
    out.append(s.observe_wifi("a0:b1:c2:d3:e4:f5", "HomeNet", "[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS]", 2437, 6, -58, "2.4", f))
    out.append(s.observe_wifi("a0:b1:c2:d3:e4:f6", "HomeNet-5G", "[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS]", 5180, 36, -66, "5", f))
    # 6 GHz channel 1 = 5955 MHz: same channel number as 2.4 GHz channel 1, only freq tells them apart.
    out.append(s.observe_wifi("a0:b1:c2:d3:e4:f7", "HomeNet-6E", "[RSN-SAE-CCMP][ESS]", 5955, 1, -71, "6", f))
    out.append(s.observe_wifi("a0:b1:c2:d3:e4:f8", "Lab6E-ch33", "[RSN-SAE-CCMP][ESS]", 6115, 33, -74, "6", f))
    out.append(s.observe_wifi("0a:00:00:00:00:01", "", "[WPA2-PSK-CCMP][ESS]", 2412, 1, -80, "2.4", f))  # hidden SSID
    out.append(s.observe_wifi("0a:00:00:00:00:02", "Café ☕ 東京 🛜", "[WPA2-PSK-CCMP][ESS]", 2462, 11, -61, "2.4", f))
    out.append(s.observe_wifi("0a:00:00:00:00:03", 'say "hi", \\ back\nslash\t\u0001', "[ESS]", 5745, 149, -77, "5", f))
    out.append(s.observe_wifi("0a:00:00:00:00:04", "é combining", "[WEP][ESS]", 2437, 6, -85, "2.4", f))
    out.append(s.observe_wifi("0a:00:00:00:00:05", "NoFixYet", "[ESS]", 2437, 6, -70, "2.4", Fix()))  # null fix
    out.append(s.observe_ble("f4:5c:89:aa:bb:cc", "Demo Watch", -64, 76, f))
    out.append(s.observe_ble("c0:ff:ee:00:00:01", "", -90, None, f))  # no name, no manufacturer data
    out.append(s.observe_ble("c0:ff:ee:00:00:02", "Tile", -82, 0x00C7, Fix()))  # BLE with null fix
    out.append(s.mark(f))
    out.append(app.status_event())           # with a GPS fix (sim GPS)
    app.gps.fix = 0
    nofix = app.status_event()                # no fix: gps lat/lon/alt/acc null
    out.append(nofix)
    ended, _ = app.sessions.start("2026-11-06T09-00-00")  # rollover ends the first session
    out.append(ended)
    # A newer scanner's event type: receivers must skip it but keep its seq.
    out.append({"t": "future", "seq": 99, "x": 1})
    write_jsonl("events.jsonl", [m for m in out if m is not None])
    return [m for m in out if m is not None]


def commands_fixture():
    cmds = [
        {"cmd": "start", "session": "2026-11-06T08-15-02"},
        {"cmd": "stop"},
        {"cmd": "replay", "from": 0},
        {"cmd": "replay", "from": 1180},
        {"cmd": "route", "name": "Fresh 5k – Ñ", "points": [[30.27, -97.73], [30.28, -97.73]],
         "turns": [{"lat": 30.28, "lon": -97.73, "dir": "right", "street": "Elm St"}]},
        {"cmd": "streets", "scanned": [[[30.27, -97.73], [30.28, -97.73]]], "fresh": [[[30.27, -97.74], [30.28, -97.74]]]},
        {"cmd": "stats", "dist": 3410.0, "moving": 1457, "pace": 352, "hr": 152, "fresh": 0.71, "newNets": 38},
        {"cmd": "stats", "dist": 0.0, "moving": 0, "pace": None, "hr": None, "fresh": None, "newNets": 0},
        {"cmd": "settings", "flip": False, "fields": ["dist", "time", "pace", "hr", "elev", "heading", "wifi", "ble", "new", "fresh"],
         "bands": {"2.4": True, "5": True, "6": False, "ble": True}, "units": "mi"},
        {"cmd": "time", "ts": T0},
    ]
    # Every one must pass the Pi's validator unchanged in meaning.
    for c in cmds:
        protocol.validate_command(c)
    write_jsonl("commands.jsonl", cmds)
    return cmds


def cap_fixtures():
    """line-at-cap.jsonl: one `streets` line of exactly CAP bytes (accepted);
    line-over-cap.jsonl: CAP + 1 bytes (senders must never send; receivers may drop)."""
    def streets_of_size(n):
        pts = []
        line = {"cmd": "streets", "scanned": [], "fresh": []}
        k = 0
        while len(protocol.encode(line)) - 1 < n - 40:
            line["fresh"].append([[round(30.2 + k * 1e-5, 5), round(-97.7 - k * 1e-5, 5)],
                                  [round(30.2001 + k * 1e-5, 5), round(-97.7001 - k * 1e-5, 5)]])
            k += 1
        # pad to the exact size with a name-like extra key receivers ignore
        base = len(protocol.encode(line)) - 1
        line["pad"] = ""
        over = len(protocol.encode(line)) - 1 - base
        line["pad"] = "x" * (n - base - over)
        data = protocol.encode(line)
        assert len(data) - 1 == n, (len(data) - 1, n)
        return line
    write_jsonl("line-at-cap.jsonl", [streets_of_size(CAP)])
    write_jsonl("line-over-cap.jsonl", [streets_of_size(CAP + 1)])


def _utf8_splits(stream, size):
    """Chunk boundaries that land inside a multi-byte UTF-8 sequence."""
    n = 0
    for offs in range(size, len(stream), size):
        if 0x80 <= stream[offs] <= 0xBF:
            n += 1
    return n


def chunk_fixtures(events):
    """stream.jsonl cut at 20 and 185 bytes (ATT MTU 23 and 188), one chunk per
    line in hex. A leading unknown-type event is padded so boundaries fall
    inside multi-byte UTF-8 sequences at both sizes (asserted)."""
    for k in range(0, 400):
        msgs = [{"t": "future", "seq": 98, "pad": "a" * k}] + events
        stream = b"".join(protocol.encode(m) for m in msgs)
        if _utf8_splits(stream, 20) > 0 and _utf8_splits(stream, 185) > 0:
            break
    else:
        raise AssertionError("no padding splits UTF-8 at both sizes")
    with open(os.path.join(HERE, "stream.jsonl"), "wb") as f:
        f.write(stream)
    for size in (20, 185):
        pieces = protocol.chunk(stream, size)
        assert b"".join(pieces) == stream
        with open(os.path.join(HERE, "stream-chunks-%d.hex" % size), "w") as f:
            for p in pieces:
                f.write(p.hex() + "\n")


def replay_gap_fixture(tmp):
    """replay-gap.jsonl: a scripted link drop and replay, from the Pi's real seq
    numbering and replay. Each line: {"dir": "scanner"|"phone"|"note", "msg": ...}."""
    clock = Clock()
    app = make_app(os.path.join(tmp, "gap"), clock)
    app.sessions.start("2026-11-06T08-15-02")
    s = app.sessions.current
    s.REOBSERVE_M = 0
    s.REOBSERVE_DB = -999
    script = []

    def scanner(m):
        script.append({"dir": "scanner", "msg": m})

    def phone(c):
        script.append({"dir": "phone", "msg": c})
        app.link.sent.clear()
        app.link.phone_command(c)
        for m in app.link.sent:
            scanner(m)

    def note(t):
        script.append({"dir": "note", "msg": t})

    note("connected: phone receives seq 1-4 (status 3 included)")
    scanner(s.observe_wifi("10:00:00:00:00:01", "A", "[ESS]", 2412, 1, -60, "2.4", fix_here(1)))
    scanner(s.observe_wifi("10:00:00:00:00:02", "B", "[ESS]", 5180, 36, -61, "5", fix_here(2)))
    scanner(app.status_event())
    scanner(s.observe_ble("20:00:00:00:00:01", "C", -70, None, fix_here(3)))
    note("link drops: seq 5-10 are produced but never reach the phone (status 7 is not logged)")
    s.observe_wifi("10:00:00:00:00:03", "D", "[ESS]", 2437, 6, -62, "2.4", fix_here(4))
    s.observe_wifi("10:00:00:00:00:04", "E", "[ESS]", 5955, 1, -63, "6", fix_here(5))
    app.status_event()
    s.observe_ble("20:00:00:00:00:02", "F", -71, 76, fix_here(6))
    s.mark(fix_here(6))
    s.observe_wifi("10:00:00:00:00:05", "G", "[ESS]", 2462, 11, -64, "2.4", fix_here(7))
    note("reconnect: hello (info read) shows the same session")
    scanner(app.hello())
    note("phone asks from its first gap (floor = 4), not its highest seq")
    phone({"cmd": "replay", "from": 4})
    note("live traffic resumes after the replay")
    scanner(app.status_event())
    scanner(s.observe_wifi("10:00:00:00:00:06", "H", "[ESS]", 2412, 1, -65, "2.4", fix_here(8)))
    scanner(app.status_event())
    scanner(app.status_event())
    note("expected: phone has 1-14 with no gaps; seq 7 (never-logged status) counted present once the replay settles")
    path = os.path.join(HERE, "replay-gap.jsonl")
    with open(path, "wb") as f:
        for line in script:
            f.write(protocol.encode(line))


def rollover_fixture(tmp):
    """session-rollover.jsonl: the scanner is on its boot session; the phone
    starts a run (`start`), the scanner ends the old session, confirms with a
    status on the new one, and seq restarts at 1."""
    clock = Clock()
    app = make_app(os.path.join(tmp, "roll"), clock)
    app.sessions.start("boot-2026-11-06T08-00-00")
    s = app.sessions.current
    s.REOBSERVE_M = 0
    s.REOBSERVE_DB = -999
    script = []

    def scanner(m):
        script.append({"dir": "scanner", "msg": m})

    def phone(c):
        script.append({"dir": "phone", "msg": c})
        app.link.sent.clear()
        app.link.phone_command(c)
        for m in app.link.sent:
            scanner(m)

    def note(t):
        script.append({"dir": "note", "msg": t})

    scanner(app.hello())
    scanner(s.observe_wifi("30:00:00:00:00:01", "Old1", "[ESS]", 2412, 1, -60, "2.4", fix_here(1)))
    scanner(app.status_event())
    note("phone starts a run: rows are held until a status/hello names the new session")
    phone({"cmd": "time", "ts": T0})
    phone({"cmd": "start", "session": "2026-11-06T08-15-02"})
    s2 = app.sessions.current
    s2.REOBSERVE_M = 0
    s2.REOBSERVE_DB = -999
    scanner(s2.observe_wifi("30:00:00:00:00:02", "New1", "[ESS]", 5180, 36, -62, "5", fix_here(2)))
    scanner(app.status_event())
    note("phone re-sends start for the same session (e.g. after reconnect): no rollover, the scanner confirms with a status")
    phone({"cmd": "start", "session": "2026-11-06T08-15-02"})
    scanner(s2.observe_ble("40:00:00:00:00:01", "New2", -70, None, fix_here(3)))
    phone({"cmd": "stop"})
    path = os.path.join(HERE, "session-rollover.jsonl")
    with open(path, "wb") as f:
        for line in script:
            f.write(protocol.encode(line))


def main():
    tmp = tempfile.mkdtemp(prefix="ww-fixtures-")
    try:
        with mock.patch("time.time", Clock(T0 / 1000.0, 0.5)), mock.patch("time.monotonic", Clock(1000.0, 0.5)):
            events = events_fixture(tmp)
            commands_fixture()
            cap_fixtures()
            chunk_fixtures(events)
            replay_gap_fixture(tmp)
            rollover_fixture(tmp)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("fixtures written to", HERE)


if __name__ == "__main__":
    main()
