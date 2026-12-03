"""PiSugar 3 through pisugar-server's plain-text TCP API (default 127.0.0.1:8423).

Queries:  "get battery" -> "battery: 78.21"
          "get battery_charging" -> "battery_charging: true"
          "rtc_rtc2pi" / "rtc_pi2rtc" -> "rtc_rtc2pi: done"
Events:   pisugar-server pushes "single", "double", "long" lines to every
          connected client when the PiSugar's custom button is pressed.
We use one connection for events and a short-lived one per query.
"""

import asyncio
import logging
from dataclasses import dataclass
from typing import Callable, Optional

log = logging.getLogger(__name__)

BUTTON_EVENTS = {"single": "tap", "double": "double", "long": "long"}


@dataclass
class Battery:
    percent: Optional[int] = None
    charging: bool = False
    plugged: bool = False


def parse_reply(line: str):
    """'battery: 78.21' -> ('battery', '78.21'); bare event lines -> (line, None)."""
    line = line.strip()
    if ":" not in line:
        return line, None
    key, value = line.split(":", 1)
    return key.strip(), value.strip()


def parse_bool(v: Optional[str]) -> bool:
    return (v or "").strip().lower() in ("true", "1", "yes")


def parse_percent(v: Optional[str]) -> Optional[int]:
    try:
        return max(0, min(100, int(round(float(v)))))
    except (TypeError, ValueError):
        return None


class PiSugar:
    has_rtc = True       # see battery.py: other backends have neither
    has_buttons = True
    name = "PiSugar"

    def __init__(self, host: str = "127.0.0.1", port: int = 8423, timeout: float = 2.0) -> None:
        self.host, self.port, self.timeout = host, port, timeout
        self.battery = Battery()
        self.available = False
        self._stop = False

    async def query(self, cmd: str) -> Optional[str]:
        key = cmd.split()[-1]
        try:
            reader, writer = await asyncio.wait_for(asyncio.open_connection(self.host, self.port), self.timeout)
        except (OSError, asyncio.TimeoutError):
            self.available = False
            return None
        try:
            writer.write((cmd + "\n").encode())
            await writer.drain()
            while True:
                line = await asyncio.wait_for(reader.readline(), self.timeout)
                if not line:
                    return None
                k, v = parse_reply(line.decode(errors="replace"))
                if k == key:
                    self.available = True
                    return v
        except (OSError, asyncio.TimeoutError):
            return None
        finally:
            writer.close()

    async def refresh(self) -> Battery:
        pct = parse_percent(await self.query("get battery"))
        if pct is not None:
            self.battery.percent = pct
        ch = await self.query("get battery_charging")
        if ch is not None:
            self.battery.charging = parse_bool(ch)
        pl = await self.query("get battery_power_plugged")
        if pl is not None:
            self.battery.plugged = parse_bool(pl)
        return self.battery

    async def rtc_to_system(self) -> bool:
        return (await self.query("rtc_rtc2pi")) is not None

    async def system_to_rtc(self) -> bool:
        return (await self.query("rtc_pi2rtc")) is not None

    async def poll(self, interval: float = 30.0) -> None:
        while not self._stop:
            await self.refresh()
            await asyncio.sleep(interval)

    async def listen_buttons(self, on_button: Callable[[str], None]) -> None:
        """on_button receives 'tap', 'double' or 'long'."""
        while not self._stop:
            try:
                reader, writer = await asyncio.open_connection(self.host, self.port)
                while not self._stop:
                    line = await reader.readline()
                    if not line:
                        break
                    k, v = parse_reply(line.decode(errors="replace"))
                    if v is None and k in BUTTON_EVENTS:
                        on_button(BUTTON_EVENTS[k])
                writer.close()
            except OSError as e:
                log.debug("pisugar: %s", e)
            await asyncio.sleep(5.0)

    def stop(self) -> None:
        self._stop = True
