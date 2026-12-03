"""Keeping the system clock right with no network: NTP > GPS > PiSugar RTC.

The Pi has no clock of its own. On a walk there is usually no NTP, so:

* At boot the PiSugar RTC is copied to the system clock, but only when the RTC
  holds a sane time (after MIN_SANE_EPOCH; a PiSugar that was never set, or
  lost its battery, reads 2000-01-01) and NTP has not already synchronized
  the clock (`timedatectl show -p NTPSynchronized`). The old behaviour, a blind
  `rtc_rtc2pi`, could replace a good NTP time with 2000.
* While running, once gpsd reports a fix with a time, the system clock is set
  from GPS when it is more than MAX_DRIFT_S off and NTP is not synchronized,
  and the result is written back to the RTC for the next boot.
* `now_ms()` is what sessions use for event / CSV timestamps: the system clock
  when it is sane, otherwise the GPS time (extrapolated from the last TPV), so
  a CSV row (which always has a fix, so always has GPS time) is never dated
  1970 or 2000 even in the seconds before the clock is set.
"""

import asyncio
import calendar
import logging
import subprocess
import sys
import time
from datetime import datetime
from typing import Callable, Optional

log = logging.getLogger(__name__)

# 2026-11-01 00:00 UTC: earlier than any real walk with this build.
MIN_SANE_EPOCH = calendar.timegm((2026, 11, 1, 0, 0, 0, 0, 0, 0))
MAX_DRIFT_S = 5.0
GPS_TIME_MAX_AGE_S = 3.0
NTP_CACHE_S = 30.0


def is_sane(ts_s: Optional[float]) -> bool:
    return ts_s is not None and ts_s >= MIN_SANE_EPOCH


def parse_rtc_time(value: Optional[str]) -> Optional[float]:
    """pisugar-server `get rtc_time` value ("2026-11-10T10:00:00.000-06:00") -> epoch s."""
    if not value:
        return None
    v = value.strip().replace("Z", "+00:00")
    try:
        dt = datetime.fromisoformat(v)
    except ValueError:
        # Python < 3.11 cannot parse every fraction width; drop the fraction.
        try:
            head, _, rest = v.partition(".")
            tz = ""
            for sep in ("+", "-"):
                if sep in rest:
                    tz = sep + rest.split(sep, 1)[1]
                    break
            dt = datetime.fromisoformat(head + tz)
        except ValueError:
            return None
    if dt.tzinfo is None:
        return calendar.timegm(dt.timetuple())
    return dt.timestamp()


class ClockKeeper:
    def __init__(self, gps_state=None, pisugar=None, *, enabled: bool = True, simulate: bool = False,
                 run: Callable = subprocess.run, now: Callable[[], float] = time.time,
                 mono: Callable[[], float] = time.monotonic,
                 linux: Optional[bool] = None) -> None:
        self.gps = gps_state
        self.pisugar = pisugar
        self.enabled = enabled
        self.simulate = simulate
        self._run = run
        self._now = now
        self._mono = mono
        self.linux = sys.platform.startswith("linux") if linux is None else linux
        self._ntp: Optional[bool] = None
        self._ntp_at = -1e9
        self.source = "system"   # what last set the clock: system | rtc | gps | phone
        self.on_set: Optional[Callable[[str], None]] = None

    # ------------------------------------------------------------ queries
    @property
    def may_set(self) -> bool:
        return self.enabled and not self.simulate and self.linux

    def ntp_synced(self) -> bool:
        if not self.linux or self.simulate:
            return False
        if self._ntp is not None and self._mono() - self._ntp_at < NTP_CACHE_S:
            return self._ntp
        try:
            r = self._run(["timedatectl", "show", "-p", "NTPSynchronized", "--value"],
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5, check=False)
            out = r.stdout.decode() if isinstance(r.stdout, bytes) else (r.stdout or "")
            self._ntp = out.strip() == "yes"
        except (OSError, subprocess.SubprocessError):
            self._ntp = False
        self._ntp_at = self._mono()
        return self._ntp

    def clock_ok(self) -> bool:
        return is_sane(self._now())

    def gps_time_s(self) -> Optional[float]:
        g = self.gps
        if g is None or g.time_ms is None or not g.has_fix:
            return None
        age = self._mono() - g.updated
        if age < 0 or age > GPS_TIME_MAX_AGE_S:
            return None
        t = g.time_ms / 1000.0 + age
        return t if is_sane(t) else None

    def now_ms(self) -> int:
        t = self._now()
        if not is_sane(t):
            g = self.gps_time_s()
            if g is not None:
                t = g
        return int(t * 1000)

    # ------------------------------------------------------------ actions
    def set_system(self, ts_s: float, source: str) -> bool:
        if not self.may_set:
            return False
        try:
            self._run(["date", "-u", "-s", "@%.3f" % ts_s], check=True,
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError) as e:
            log.warning("could not set clock from %s: %s", source, e)
            return False
        self.source = source
        if self.on_set is not None:
            self.on_set(source)
        return True

    async def _to_rtc(self) -> None:
        if self.pisugar is not None:
            try:
                await self.pisugar.system_to_rtc()
            except Exception as e:  # pisugar-server missing is not fatal
                log.debug("rtc write: %s", e)

    async def at_boot(self) -> str:
        """RTC -> system, only when the RTC is sane and NTP has not synced. Returns what happened."""
        if not self.may_set or self.pisugar is None:
            return "skip"
        if self.ntp_synced():
            log.info("clock: NTP synchronized, RTC not applied")
            await self._to_rtc()  # keep the RTC fresh for the next offline boot
            return "ntp"
        rtc = parse_rtc_time(await self.pisugar.query("get rtc_time"))
        if not is_sane(rtc):
            log.warning("clock: PiSugar RTC not set (%s); waiting for GPS or the phone", rtc)
            return "rtc-insane"
        if abs(self._now() - rtc) <= MAX_DRIFT_S:
            return "rtc-close"
        if await self.pisugar.rtc_to_system():
            self.source = "rtc"
            log.info("clock: set from PiSugar RTC")
            if self.on_set is not None:
                self.on_set("rtc")
            return "rtc"
        return "rtc-failed"

    async def check_gps(self) -> bool:
        """Set the clock from GPS when it is off by > MAX_DRIFT_S and NTP is not synced."""
        if not self.may_set:
            return False
        g = self.gps_time_s()
        if g is None or abs(self._now() - g) <= MAX_DRIFT_S:
            return False
        if self.ntp_synced():
            return False
        log.info("clock: %.1f s off GPS, setting it from GPS", self._now() - g)
        if self.set_system(g, "gps"):
            await self._to_rtc()
            return True
        return False

    async def set_from_phone(self, ts_ms: int) -> bool:
        if not self.may_set or abs(self._now() * 1000 - ts_ms) < MAX_DRIFT_S * 1000:
            return False
        if self.ntp_synced():
            return False
        log.info("clock: setting from phone (drift %.1f s)", abs(self._now() * 1000 - ts_ms) / 1000.0)
        if self.set_system(ts_ms / 1000.0, "phone"):
            await self._to_rtc()
            return True
        return False

    async def run(self, interval: float = 10.0) -> None:
        while True:
            await asyncio.sleep(interval)
            await self.check_gps()
