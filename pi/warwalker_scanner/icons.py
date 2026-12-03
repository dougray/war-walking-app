"""1-bit pixel-art icon set for the e-ink pages ("handheld GPS meets radar").

Every icon is a list of strings, '#' = ink. They are drawn pixel by pixel, so
they stay perfectly crisp on the panel at 1x and never get anti-aliased.
`draw_icon(d, name, x, y, fill)` puts the top-left corner at (x, y);
`icon_size(name)` gives (w, h).
"""

from typing import Dict, List, Tuple

ICONS: Dict[str, List[str]] = {
    # satellite: two solar panels and a body, 9x9
    "sat": [
        "###......",
        "###.#....",
        "###..#...",
        "....###..",
        "...#####.",
        "....###..",
        ".....#.##",
        "......###",
        "......###",
    ],
    # wifi arcs, 11x9 (dot + three arcs)
    "wifi": [
        "..#######..",
        ".#.......#.",
        "#..#####..#",
        "..#.....#..",
        ".#..###..#.",
        "...#...#...",
        "...........",
        ".....#.....",
        "....###....",
    ],
    # smaller wifi, 9x7 (used in front of band numbers)
    "wifi_s": [
        ".#######.",
        "#.......#",
        "..#####..",
        ".#.....#.",
        "...###...",
        "....#....",
        "...###...",
    ],
    # bluetooth rune, 7x11
    "bt": [
        "...#...",
        "...##..",
        "...#.#.",
        "#..#..#",
        ".#.#.#.",
        "..###..",
        ".#.#.#.",
        "#..#..#",
        "...#.#.",
        "...##..",
        "...#...",
    ],
    # phone handset (portrait), 6x9
    "phone": [
        ".####.",
        "#....#",
        "#....#",
        "#....#",
        "#....#",
        "#....#",
        "#....#",
        "#.##.#",
        ".####.",
    ],
    # radio waves to the right of the phone glyph when the link is up, 3x9
    "waves": [
        "#..",
        ".#.",
        "..#",
        "#.#",
        "#.#",
        "#.#",
        "..#",
        ".#.",
        "#..",
    ],
    # small cross used after the phone glyph when the link is down, 5x5
    "x5": [
        "#...#",
        ".#.#.",
        "..#..",
        ".#.#.",
        "#...#",
    ],
    # USB radio adapter: antenna ball with waves on a stick, 9x9
    "antenna": [
        ".#.....#.",
        "#..###..#",
        "#.#####.#",
        "#..###..#",
        ".#..#..#.",
        "....#....",
        "....#....",
        "...###...",
        "..#####..",
    ],
    # log file: page with a folded corner and lines, 8x10
    "log": [
        "#####...",
        "#...##..",
        "#...#.#.",
        "#...####",
        "#......#",
        "#.####.#",
        "#......#",
        "#.####.#",
        "#......#",
        "########",
    ],
    # footsteps, 11x11
    "steps": [
        ".###.......",
        "#####......",
        "#####..###.",
        "#####.#####",
        ".###..#####",
        "......#####",
        ".###...###.",
        ".###.......",
        "......###..",
        "......###..",
    ],
    # flag (route end / turn point), 8x11
    "flag": [
        "##......",
        "#####...",
        "#######.",
        "########",
        "#####...",
        "##......",
        "#.......",
        "#.......",
        "#.......",
        "#.......",
        "###.....",
    ],
    # warning triangle, 11x10
    "warn": [
        ".....#.....",
        "....###....",
        "....#.#....",
        "...#.#.#...",
        "...#.#.#...",
        "..#..#..#..",
        "..#.....#..",
        ".#...#...#.",
        ".#.......#.",
        "###########",
    ],
    "heart": [
        ".##...##.",
        "####.####",
        "#########",
        "#########",
        ".#######.",
        "..#####..",
        "...###...",
        "....#....",
    ],
    # stopwatch, 9x10
    "clock": [
        "...###...",
        "....#....",
        "..#####..",
        ".#..#..#.",
        "#...#...#",
        "#...##..#",
        "#.......#",
        ".#.....#.",
        "..#####..",
        ".........",
    ],
    "check": [
        "......#",
        ".....##",
        "#...##.",
        "##.##..",
        ".###...",
        "..#....",
    ],
    "cross": [
        "#....#",
        "##..##",
        ".####.",
        ".####.",
        "##..##",
        "#....#",
    ],
    # charging bolt drawn inside the battery, 5x7
    "bolt": [
        "..##.",
        ".##..",
        "##...",
        "#####",
        "...##",
        "..##.",
        ".##..",
    ],
    # small turn arrows, 11x11 (2 px strokes)
    "turn_right": [
        "......#....",
        "......##...",
        "......###..",
        "..########.",
        "..#########",
        "..##..###..",
        "..##..##...",
        "..##..#....",
        "..##.......",
        "..##.......",
        "..##.......",
    ],
    "turn_slight-right": [
        "...#######.",
        "......####.",
        ".....#####.",
        "....######.",
        "...###..##.",
        "..###...#..",
        "..##.......",
        "..##.......",
        "..##.......",
        "..##.......",
        "..##.......",
    ],
    "turn_straight": [
        ".....#.....",
        "....###....",
        "...#####...",
        "..#######..",
        ".####.####.",
        "....###....",
        "....###....",
        "....###....",
        "....###....",
        "....###....",
        "....###....",
    ],
    "turn_uturn": [
        "..######...",
        ".########..",
        ".##....##..",
        ".##....##..",
        ".##....##..",
        ".##....##..",
        ".##..######",
        ".##...####.",
        ".##....##..",
        ".##........",
        ".##........",
    ],
}


def _mirror(rows: List[str]) -> List[str]:
    return [r[::-1] for r in rows]


ICONS["turn_left"] = _mirror(ICONS["turn_right"])
ICONS["turn_slight-left"] = _mirror(ICONS["turn_slight-right"])
ICONS["turn_sharp-right"] = ICONS["turn_right"]
ICONS["turn_sharp-left"] = ICONS["turn_left"]
ICONS["turn_u-turn"] = ICONS["turn_uturn"]
ICONS["turn_arrive"] = ICONS["flag"]


def icon_size(name: str) -> Tuple[int, int]:
    rows = ICONS[name]
    return len(rows[0]), len(rows)


def draw_icon(d, name: str, x: int, y: int, fill: int = 0) -> Tuple[int, int]:
    """Draw icon `name` with its top-left at (x, y); returns (w, h)."""
    rows = ICONS[name]
    x, y = int(round(x)), int(round(y))
    pts = [(x + i, y + j) for j, r in enumerate(rows) for i, c in enumerate(r) if c == "#"]
    d.point(pts, fill=fill)
    return len(rows[0]), len(rows)
