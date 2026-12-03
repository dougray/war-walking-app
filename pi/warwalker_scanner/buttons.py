"""The two extra GPIO buttons (prev / next). gpiozero is imported lazily so the
package works on a dev machine without it."""

import asyncio
import logging
from typing import Callable, List, Optional

log = logging.getLogger(__name__)


class GpioButtons:
    def __init__(self, prev_pin: int, next_pin: int, bounce: float = 0.05) -> None:
        self.prev_pin, self.next_pin, self.bounce = prev_pin, next_pin, bounce
        self._buttons: List = []

    def start(self, loop: asyncio.AbstractEventLoop, on_button: Callable[[str], None]) -> bool:
        try:
            from gpiozero import Button
        except ImportError:
            log.warning("gpiozero not installed, prev/next buttons disabled")
            return False
        try:
            for pin, name in ((self.prev_pin, "prev"), (self.next_pin, "next")):
                b = Button(pin, pull_up=True, bounce_time=self.bounce)
                # gpiozero calls back on its own thread; hop onto the asyncio loop.
                b.when_pressed = (lambda n=name: loop.call_soon_threadsafe(on_button, n))
                self._buttons.append(b)
        except Exception as e:  # no GPIO (not a Pi), pin busy, ...
            log.warning("GPIO buttons unavailable: %s", e)
            return False
        return True

    def close(self) -> None:
        for b in self._buttons:
            b.close()
        self._buttons = []


class FakeButtons:
    """Presses buttons on a schedule: [(seconds_from_start, 'next'|'prev'|'tap'|...), ...]."""

    def __init__(self, script: Optional[List] = None) -> None:
        self.script = script or []

    async def run(self, on_button: Callable[[str], None]) -> None:
        t = 0.0
        for at, name in self.script:
            await asyncio.sleep(max(0.0, at - t))
            t = at
            on_button(name)
