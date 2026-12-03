"""Finding 4: the RTC must not clobber NTP / be applied when unset; GPS sets the clock."""
import asyncio
import calendar
import subprocess
from types import SimpleNamespace

from warwalker_scanner.clock import MIN_SANE_EPOCH, ClockKeeper, is_sane, parse_rtc_time
from warwalker_scanner.gps import GpsState
from warwalker_scanner.session import SessionManager

GOOD = calendar.timegm((2026, 11, 10, 18, 0, 0, 0, 0, 0))


class Runner:
    def __init__(self, ntp="no"):
        self.ntp = ntp
        self.calls = []

    def __call__(self, args, **kw):
        self.calls.append(args)
        if args[0] == "timedatectl":
            return SimpleNamespace(stdout=(self.ntp + "\n").encode(), returncode=0)
        return SimpleNamespace(stdout=b"", returncode=0)

    @property
    def date_sets(self):
        return [a for a in self.calls if a[0] == "date"]


class Sugar:
    def __init__(self, rtc):
        self.rtc = rtc
        self.rtc2pi = 0
        self.pi2rtc = 0

    async def query(self, cmd):
        assert cmd == "get rtc_time"
        return self.rtc

    async def rtc_to_system(self):
        self.rtc2pi += 1
        return True

    async def system_to_rtc(self):
        self.pi2rtc += 1
        return True


def keeper(now, rtc=None, ntp="no", gps=None, mono=lambda: 100.0):
    r = Runner(ntp)
    sugar = Sugar(rtc)
    k = ClockKeeper(gps, sugar, run=r, now=lambda: now, mono=mono, linux=True)
    return k, r, sugar


def test_parse_rtc_time():
    assert parse_rtc_time("2026-11-10T12:00:00.000-06:00") == GOOD
    assert parse_rtc_time("2026-11-10T18:00:00Z") == GOOD
    assert parse_rtc_time("garbage") is None and parse_rtc_time(None) is None
    assert not is_sane(parse_rtc_time("2000-01-01T00:00:12.000+00:00"))
    assert is_sane(GOOD) and not is_sane(0) and not is_sane(MIN_SANE_EPOCH - 1)


def test_unset_rtc_is_not_applied():
    k, r, sugar = keeper(now=5.0, rtc="2000-01-01T00:00:40.000+00:00")
    assert asyncio.run(k.at_boot()) == "rtc-insane"
    assert sugar.rtc2pi == 0


def test_rtc_not_applied_when_ntp_synced():
    k, r, sugar = keeper(now=GOOD, rtc="2026-11-01T00:00:00Z", ntp="yes")
    assert asyncio.run(k.at_boot()) == "ntp"
    assert sugar.rtc2pi == 0 and sugar.pi2rtc == 1  # NTP time saved to the RTC instead


def test_sane_rtc_applied_without_ntp():
    k, r, sugar = keeper(now=5.0, rtc="2026-11-10T12:00:00-06:00")
    assert asyncio.run(k.at_boot()) == "rtc"
    assert sugar.rtc2pi == 1


def gps_fix(time_s, updated=100.0):
    g = GpsState(fix=3, lat=30.27, lon=-97.74)
    g.time_ms = int(time_s * 1000)
    g.updated = updated
    return g


def test_gps_sets_clock_when_off_and_no_ntp():
    k, r, sugar = keeper(now=946684800.0, gps=gps_fix(GOOD))  # system thinks it is 2000
    assert asyncio.run(k.check_gps()) is True
    assert r.date_sets == [["date", "-u", "-s", "@%.3f" % GOOD]]
    assert sugar.pi2rtc == 1 and k.source == "gps"


def test_gps_leaves_clock_alone_within_5s_or_when_ntp_synced():
    k, r, _ = keeper(now=GOOD + 3, gps=gps_fix(GOOD))
    assert asyncio.run(k.check_gps()) is False
    k, r, _ = keeper(now=GOOD + 60, gps=gps_fix(GOOD), ntp="yes")
    assert asyncio.run(k.check_gps()) is False and r.date_sets == []


def test_stale_gps_time_ignored():
    k, r, _ = keeper(now=0.0, gps=gps_fix(GOOD, updated=10.0), mono=lambda: 100.0)
    assert k.gps_time_s() is None
    assert asyncio.run(k.check_gps()) is False


def test_now_ms_uses_gps_while_system_clock_is_1970():
    k, _, _ = keeper(now=12.0, gps=gps_fix(GOOD, updated=99.0), mono=lambda: 100.0)
    assert k.now_ms() == (GOOD + 1) * 1000
    k2, _, _ = keeper(now=12.0)
    assert k2.now_ms() == 12000  # nothing better known


def test_simulate_never_sets_clock():
    r = Runner()
    k = ClockKeeper(gps_fix(GOOD), Sugar(None), simulate=True, run=r, now=lambda: 0.0, linux=True)
    assert asyncio.run(k.check_gps()) is False and r.calls == []


def test_boot_session_named_after_clock_is_fixed(tmp_path):
    t = {"now": 3.0}
    m = SessionManager(str(tmp_path), now_ms=lambda: int(t["now"] * 1000),
                       clock_ok=lambda: is_sane(t["now"]))
    _, s = m.start()
    assert s.provisional and s.name.startswith("unsynced-")
    assert not m.fix_provisional_name()  # clock still wrong
    t["now"] = GOOD
    assert m.fix_provisional_name()
    assert not s.name.startswith(("unsynced", "1970", "2000")) and s.name.startswith("2026-11-")
    import os
    assert os.path.exists(s.csv_path) and os.path.exists(s.events.path)
    assert s.csv_path.endswith("WigleWifi_%s.csv" % s.name)
    # the open files still work after the rename
    from warwalker_scanner.session import Fix
    s.observe_wifi("aa:bb:cc:dd:ee:ff", "x", "[ESS]", 2412, 1, -50, "2.4", Fix(30.2, -97.7))
    s.flush()
    assert "aa:bb:cc:dd:ee:ff" in open(s.csv_path).read()
    assert m.stop()["file"] == "WigleWifi_%s.csv" % s.name


def test_csv_row_time_from_gps_before_clock_set(tmp_path):
    """A row always has a fix, so it is always dated by GPS even before the clock is set."""
    k, _, _ = keeper(now=12.0, gps=gps_fix(GOOD, updated=100.0))
    m = SessionManager(str(tmp_path), now_ms=k.now_ms, clock_ok=k.clock_ok)
    _, s = m.start()
    from warwalker_scanner.session import Fix
    s.observe_wifi("aa:bb:cc:dd:ee:ff", "x", "[ESS]", 2412, 1, -50, "2.4", Fix(30.2, -97.7))
    s.flush()
    row = open(s.csv_path).read().splitlines()[-1]
    assert ",2026-11-10 18:00:00," in row
