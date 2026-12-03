"""Route following (next turn, distance, bearing) and page selection logic."""

import json
import os
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Tuple

from .geo import LatLon, bearing_deg, haversine_m

PAGES = ("compass", "map", "trip", "sats")


@dataclass
class Turn:
    lat: float
    lon: float
    dir: str = "straight"   # left | right | slight-left | slight-right | sharp-left | sharp-right | straight | uturn | arrive
    street: str = ""


class RouteTracker:
    PASS_RADIUS_M = 20.0

    def __init__(self) -> None:
        self.name = ""
        self.points: List[LatLon] = []
        self.turns: List[Turn] = []
        self.index = 0
        self.passed_count = 0

    def set_route(self, name: str, points: List[List[float]], turns: List[Dict[str, Any]]) -> None:
        self.name = name
        self.points = [(p[0], p[1]) for p in points]
        self.turns = [Turn(t["lat"], t["lon"], t.get("dir", "straight"), t.get("street", "")) for t in turns]
        self.index = 0

    @property
    def active(self) -> bool:
        return bool(self.points) or bool(self.turns)

    @property
    def next_turn(self) -> Optional[Turn]:
        return self.turns[self.index] if self.index < len(self.turns) else None

    def update(self, pos: Optional[LatLon]) -> bool:
        """Advance past turns we reached. Returns True if the next turn changed."""
        if pos is None or self.index >= len(self.turns):
            return False
        changed = False
        # Reaching any of the next few turns counts (a turn may be cut short).
        for i in range(self.index, min(len(self.turns), self.index + 3)):
            t = self.turns[i]
            if haversine_m(pos, (t.lat, t.lon)) <= self.PASS_RADIUS_M:
                self.index = i + 1
                self.passed_count += 1
                changed = True
        return changed

    def distance_to_turn(self, pos: Optional[LatLon]) -> Optional[float]:
        t = self.next_turn
        if pos is None or t is None:
            return None
        return haversine_m(pos, (t.lat, t.lon))

    def bearing_to_turn(self, pos: Optional[LatLon]) -> Optional[float]:
        t = self.next_turn
        if pos is None or t is None:
            return None
        return bearing_deg(pos, (t.lat, t.lon))


class PageController:
    """Current page, remembered across restarts; auto-jumps to Map before a turn."""

    JUMP_M = 150.0

    def __init__(self, state_path: Optional[str] = None) -> None:
        self.state_path = state_path
        self.page = "compass"
        self.auto_return: Optional[str] = None   # page to go back to after the turn
        self._jumped_for: Optional[int] = None    # turn index we already auto-jumped for
        self._load()

    def _load(self) -> None:
        if not self.state_path:
            return
        try:
            with open(self.state_path) as f:
                p = json.load(f).get("page")
            if p in PAGES:
                self.page = p
        except (OSError, ValueError, AttributeError):
            pass

    def _save(self) -> None:
        if not self.state_path:
            return
        try:
            tmp = self.state_path + ".tmp"
            with open(tmp, "w") as f:
                json.dump({"page": self.page}, f)
            os.replace(tmp, self.state_path)
        except OSError:
            pass

    def step(self, delta: int) -> str:
        i = PAGES.index(self.page)
        self.page = PAGES[(i + delta) % len(PAGES)]
        self.auto_return = None  # the user took over
        self._save()
        return self.page

    def next(self) -> str:
        return self.step(1)

    def prev(self) -> str:
        return self.step(-1)

    def on_route_progress(self, turn_index: Optional[int], dist_to_turn: Optional[float]) -> str:
        """Call on every update. Jumps to Map within JUMP_M of the next turn
        (once per turn) and goes back once that turn is passed."""
        if self.auto_return is not None and (turn_index != self._jumped_for):
            self.page = self.auto_return
            self.auto_return = None
            self._save()
        if (turn_index is not None and dist_to_turn is not None and dist_to_turn <= self.JUMP_M
                and self._jumped_for != turn_index):
            self._jumped_for = turn_index
            if self.page != "map":
                self.auto_return = self.page
                self.page = "map"
        return self.page
