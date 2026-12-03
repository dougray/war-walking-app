import json
import os

from warwalker_scanner.session import Fix, SessionManager, safe_name

FIX = Fix(30.27903, -97.73863, 162.0, 4.0)


class Clock:
    def __init__(self):
        self.t = 1793975400000

    def __call__(self):
        self.t += 100
        return self.t


def mgr(tmp_path):
    return SessionManager(str(tmp_path), now_ms=Clock())


def test_boot_session_then_phone_rollover(tmp_path):
    m = mgr(tmp_path)
    ended, s1 = m.start()
    assert ended is None
    s1.observe_wifi("aa:bb:cc:dd:ee:ff", "Home", "[WPA2-PSK-CCMP][ESS]", 5180, 36, -67, "5", FIX)
    ended, s2 = m.start("2026-11-06T08-15-02")
    assert ended["t"] == "ended" and ended["session"] == s1.name and ended["rows"] == 1
    assert ended["file"] == "WigleWifi_%s.csv" % s1.name
    assert s2.name == "2026-11-06T08-15-02"
    assert os.path.exists(os.path.join(str(tmp_path), "WigleWifi_2026-11-06T08-15-02.csv"))
    # the same start again is a no-op (phone reconnect)
    ended, s3 = m.start("2026-11-06T08-15-02")
    assert ended is None and s3 is s2


def test_seq_monotonic_and_replay_from(tmp_path):
    m = mgr(tmp_path)
    _, s = m.start("run")
    evs = []
    for i in range(10):
        evs.append(s.observe_wifi("aa:bb:cc:dd:ee:%02x" % i, "n%d" % i, "[ESS]", 2412, 1, -60, "2.4", FIX))
    evs.append(s.observe_ble("11:22:33:44:55:66", "Fitbit", -80, 224, FIX))
    evs.append(s.mark(FIX))
    seqs = [e["seq"] for e in evs]
    assert seqs == list(range(1, 13))
    replayed = list(s.replay(9))
    assert [e["seq"] for e in replayed] == [10, 11, 12]
    assert replayed[-1]["t"] == "mark"
    assert list(s.replay(12)) == []
    assert len(list(s.replay(0))) == 12


def test_replay_skips_torn_line(tmp_path):
    m = mgr(tmp_path)
    _, s = m.start("torn")
    s.observe_wifi("aa:bb:cc:dd:ee:01", "a", "[ESS]", 2412, 1, -60, "2.4", FIX)
    s.events.flush()
    with open(s.events.path, "a") as f:
        f.write('{"t":"wifi","seq":2,"ts"')
    assert [e["seq"] for e in s.replay(0)] == [1]


def test_unique_counts_per_band_and_reobservation(tmp_path):
    m = mgr(tmp_path)
    _, s = m.start("c")
    assert s.observe_wifi("aa:00:00:00:00:01", "a", "[ESS]", 2412, 1, -70, "2.4", FIX)
    assert s.observe_wifi("aa:00:00:00:00:01", "a", "[ESS]", 2412, 1, -69, "2.4", FIX) is None  # same place
    assert s.observe_wifi("aa:00:00:00:00:01", "a", "[ESS]", 2412, 1, -60, "2.4", FIX)  # 10 dB stronger
    moved = Fix(30.2800, -97.73863, 162.0, 4.0)  # ~100 m north
    assert s.observe_wifi("aa:00:00:00:00:01", "a", "[ESS]", 2412, 1, -75, "2.4", moved)
    s.observe_wifi("aa:00:00:00:00:02", "b", "[ESS]", 5180, 36, -70, "5", FIX)
    s.observe_wifi("aa:00:00:00:00:03", "c", "[WPA3-SAE-CCMP][ESS]", 6135, 37, -70, "6", FIX)
    s.observe_ble("11:22:33:44:55:66", "", -80, None, FIX)
    assert s.counts == {"2.4": 1, "5": 1, "6": 1, "ble": 1}
    assert s.rows == 6


def test_no_fix_rows_are_events_not_csv(tmp_path):
    m = mgr(tmp_path)
    _, s = m.start("nofix")
    ev = s.observe_wifi("aa:00:00:00:00:01", "a", "[ESS]", 2412, 1, -70, "2.4", Fix())
    assert ev["lat"] is None and ev["lon"] is None and ev["alt"] is None and ev["acc"] is None
    assert s.rows == 0
    # gaining a fix later logs the network again, now with a location
    ev2 = s.observe_wifi("aa:00:00:00:00:01", "a", "[ESS]", 2412, 1, -70, "2.4", FIX)
    assert ev2 is not None and s.rows == 1


def test_stop_writes_last_run_summary(tmp_path):
    m = mgr(tmp_path)
    _, s = m.start("sum")
    s.track(Fix(30.0, -97.0))
    s.track(Fix(30.0005, -97.0))
    s.observe_wifi("aa:00:00:00:00:01", "a", "[ESS]", 2412, 1, -70, "2.4", FIX)
    ev = m.stop()
    assert ev["t"] == "ended" and m.current is None
    summary = json.load(open(m.summary_path))
    assert summary["session"] == "sum" and summary["rows"] == 1
    assert summary["counts"]["2.4"] == 1 and 50 < summary["dist_m"] < 60
    assert m.stop() is None


def test_safe_name():
    assert safe_name("2026-11-06T08-15-02") == "2026-11-06T08-15-02"
    assert safe_name("../../etc/passwd") == "etc-passwd"
    assert "/" not in safe_name("a/b c")
