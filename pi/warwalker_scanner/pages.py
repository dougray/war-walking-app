"""Pure-PIL renderer for the e-ink pages (portrait 122x250, 1-bit).

Look: "handheld GPS meets radar" -- the 1-bit cousin of the phone app's Night
Radar theme. A solid black header (clock, satellites, phone link, page dots,
battery), then Compass, Map, Trip computer or Satellites & radios, plus the
menu / calibration overlays, the boot splash and the power-off summary card.

Rules that keep it crisp and kind to partial refresh:
* Everything is drawn without anti-aliasing (fontmode "1").
* Small text uses the Spleen bitmap fonts (6x12 labels, 8x16 values, 5x8
  only for satellite PRNs), loaded at their native strike so every glyph is
  pixel-perfect. Big numbers use DejaVu Sans Condensed Bold.
* Big areas are solid white or solid black; dither patterns appear only in
  small regions (radar sweep, map heading cone) and are sparse.
"""

import math
import os
import time
from functools import lru_cache
from typing import Callable, Dict, List, Optional, Sequence, Tuple

from PIL import Image, ImageDraw, ImageFont

from .geo import compass_point, format_ddm, to_local_m
from .icons import draw_icon, icon_size
from .model import ScreenModel

W, H = 122, 250
HEADER_H = 13
BLACK, WHITE = 0, 1
PAGE_ORDER = ("compass", "map", "trip", "sats")

_FONT_DIR = os.path.join(os.path.dirname(__file__), "fonts")
_FONT_FILES = {
    "mono": "DejaVuSansMono.ttf", "monob": "DejaVuSansMono-Bold.ttf", "sansb": "DejaVuSans-Bold.ttf",
    "cond": "DejaVuSansCondensed-Bold.ttf",
    # Spleen bitmap strikes: the size is fixed by the file
    "px": "spleen-6x12.otb", "px8": "spleen-8x16.otb", "px5": "spleen-5x8.otb",
}
_PIXEL_SIZE = {"px": 12, "px8": 16, "px5": 8}
# offset from the drawing origin (anchor "la") to the top of a capital letter
_PIXEL_CAP_TOP = {"px": 1, "px8": 2, "px5": 1}
_PIXEL_CAP_H = {"px": 8, "px8": 10, "px5": 6}


@lru_cache(maxsize=None)
def font(kind: str, size: int = 0) -> ImageFont.FreeTypeFont:
    if kind in _PIXEL_SIZE:
        size = _PIXEL_SIZE[kind]
    return ImageFont.truetype(os.path.join(_FONT_DIR, _FONT_FILES[kind]), size)


def label_font():
    return font("px")


def new_canvas() -> Tuple[Image.Image, ImageDraw.ImageDraw]:
    im = Image.new("1", (W, H), WHITE)
    d = ImageDraw.Draw(im)
    d.fontmode = "1"
    return im, d


def text_w(d: ImageDraw.ImageDraw, s: str, f) -> int:
    l, t, r, b = d.textbbox((0, 0), s, font=f)
    return r - l


def px_w(s: str, kind: str = "px") -> int:
    return len(s) * {"px": 6, "px8": 8, "px5": 5}[kind]


def fit(d: ImageDraw.ImageDraw, s: str, kind: str, size: int, max_w: int, min_size: int = 9):
    while size > min_size and text_w(d, s, font(kind, size)) > max_w:
        size -= 1
    return font(kind, size)


def clip_text(d, s: str, kind: str, size: int, max_w: int, min_size: int = 8):
    """Shrink to min_size, then cut with a trailing '.' so the text never crosses max_w."""
    f = fit(d, s, kind, size, max_w, min_size)
    if text_w(d, s, f) <= max_w:
        return s, f
    while s and text_w(d, s + ".", f) > max_w:
        s = s[:-1]
    return s.rstrip() + ".", f


def clip_px(s: str, max_w: int, kind: str = "px") -> str:
    """Cut a bitmap-font string to max_w pixels with a trailing '.'."""
    if px_w(s, kind) <= max_w:
        return s
    n = max(0, max_w // px_w("x", kind) - 1)
    return s[:n].rstrip() + "."


def ptext(d, x, y, s: str, kind: str = "px", fill=BLACK, align: str = "l"):
    """Bitmap-font text; (x, y) is the top of the capitals. align l / c / r."""
    w = px_w(s, kind)
    if align == "c":
        x -= w // 2
    elif align == "r":
        x -= w
    d.text((int(x), int(y) - _PIXEL_CAP_TOP[kind]), s, font=font(kind), fill=fill, anchor="la")
    return w


def big(d, x, y, s: str, size: int, max_w: int, fill=BLACK, anchor: str = "ls", min_size: int = 12):
    """Big condensed-bold number with its baseline at y."""
    f = fit(d, s, "cond", size, max_w, min_size)
    d.text((x, y), s, font=f, fill=fill, anchor=anchor)
    return text_w(d, s, f)


def hline(d, y, w=1, x0=0, x1=W):
    d.rectangle([x0, y, x1 - 1, y + w - 1], fill=BLACK)


def vline(d, x, y0, y1, w=1):
    d.rectangle([x, y0, x + w - 1, y1 - 1], fill=BLACK)


def label(d, xy, s):
    ptext(d, xy[0], xy[1], s)


def cell(d, x0, y0, x1, y1, fill=WHITE):
    d.rounded_rectangle([x0, y0, x1, y1], radius=4, outline=BLACK, fill=fill)


def rot(pts: Sequence[Tuple[float, float]], deg: float, cx: float, cy: float, scale: float = 1.0):
    a = math.radians(deg)
    ca, sa = math.cos(a), math.sin(a)
    return [(cx + scale * (x * ca - y * sa), cy + scale * (x * sa + y * ca)) for x, y in pts]


def dither_sector(d, cx, cy, r0, r1, a0, a1, density=None, fill=BLACK, skip=None):
    """Sparse ordered-dither fill of a ring sector (screen degrees, 0 = up, clockwise).

    density(t) -> 1, 2, 4 or 8 (pixels per 16) for t in 0..1 from a0 to a1.
    """
    density = density or (lambda t: 2)
    bayer = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
    span = (a1 - a0) % 360 or 360
    pts = []
    for y in range(int(cy - r1), int(cy + r1) + 1):
        for x in range(int(cx - r1), int(cx + r1) + 1):
            dx, dy = x - cx, y - cy
            rr = math.hypot(dx, dy)
            if rr < r0 or rr > r1:
                continue
            a = (math.degrees(math.atan2(dx, -dy)) - a0) % 360
            if a > span:
                continue
            if bayer[y % 4][x % 4] < density(a / span):
                if skip is None or not skip(x, y):
                    pts.append((x, y))
    d.point(pts, fill=fill)


def dotted_circle(d, cx, cy, r, step=3, fill=BLACK):
    n = max(8, int(2 * math.pi * r / step))
    d.point([(round(cx + r * math.sin(2 * math.pi * k / n)), round(cy - r * math.cos(2 * math.pi * k / n)))
             for k in range(n)], fill=fill)


# ------------------------------------------------------------------- icons

def sat_icon(d, x, y, fill=WHITE):
    draw_icon(d, "sat", x, y, fill)


def battery_icon(d, x, y, pct: Optional[int], charging: bool, fill=WHITE):
    """15x9 battery at (x, y): body, nub, 4-segment fill level, bolt when charging."""
    d.rectangle([x, y, x + 12, y + 8], outline=fill)
    d.rectangle([x + 13, y + 3, x + 14, y + 5], fill=fill)
    if charging:
        draw_icon(d, "bolt", x + 4, y + 1, fill)
        return
    if pct is None:
        d.point([(x + 5, y + 4), (x + 7, y + 4)], fill=fill)
        return
    segs = int(math.ceil(max(0, min(100, pct)) / 25.0))
    for i in range(segs):
        d.rectangle([x + 2 + i * 2 + i, y + 2, x + 3 + i * 2 + i, y + 6], fill=fill)


def turn_icon(d, x, y, s, direction: Optional[str], fill=BLACK):
    """Turn arrow in an s x s box at (x, y): pixel art up to 12 px, drawn above that."""
    dname = (direction or "straight").lower()
    if dname not in ("right", "left", "sharp-right", "sharp-left", "slight-right", "slight-left",
                     "uturn", "u-turn", "arrive", "straight"):
        dname = "straight"
    if s <= 12:
        draw_icon(d, "turn_" + dname, x + (s - 11) // 2, y + (s - 11) // 2, fill)
        return
    w = max(3, int(round(s / 6.0)))
    head = max(6, int(round(s * 0.42)))
    if dname in ("right", "left", "sharp-right", "sharp-left"):
        sign = 1 if "right" in dname else -1
        sx = x + (s * 0.3 if sign > 0 else s * 0.7)
        ty = y + s * 0.38
        tip = x + s if sign > 0 else x
        d.rectangle([sx - w / 2, ty - w / 2, sx + w / 2 - 1, y + s - 1], fill=fill)
        d.rectangle(sorted([sx - w / 2, tip - sign * head * 0.8])[:1] + [ty - w / 2] +
                    sorted([sx - w / 2, tip - sign * head * 0.8])[1:] + [ty + w / 2 - 1], fill=fill)
        d.polygon([(tip, ty), (tip - sign * head, ty - head * 0.75), (tip - sign * head, ty + head * 0.75)],
                  fill=fill)
    elif dname in ("slight-right", "slight-left"):
        sign = 1 if "right" in dname else -1
        bx = x + s / 2 - sign * s * 0.18
        d.line([(bx, y + s), (bx, y + s * 0.62)], fill=fill, width=w)
        tip = (x + s / 2 + sign * s * 0.42, y + s * 0.04)
        d.line([(bx, y + s * 0.62), (tip[0] - sign * head * 0.45, tip[1] + head * 0.45)], fill=fill, width=w,
               joint="curve")
        pts = rot([(0, 0), (-head * 0.75, head), (head * 0.75, head)], sign * 45, 0, 0)
        d.polygon([(tip[0] + px, tip[1] + py) for px, py in pts], fill=fill)
    elif dname in ("uturn", "u-turn"):
        r = s * 0.26
        lx, rx = x + s * 0.72, x + s * 0.22
        top = y + s * 0.12
        d.line([(lx, y + s), (lx, top + r)], fill=fill, width=w)
        d.arc([rx - w / 2, top - w / 2, lx + w / 2, top + 2 * r], 180, 360, fill=fill, width=w)
        d.line([(rx, top + r), (rx, y + s - head)], fill=fill, width=w)
        d.polygon([(rx, y + s), (rx - head * 0.75, y + s - head), (rx + head * 0.75, y + s - head)], fill=fill)
    elif dname == "arrive":
        pole = x + s * 0.22
        d.rectangle([pole, y + 1, pole + w - 1, y + s - 1], fill=fill)
        d.polygon([(pole + w, y + 1), (x + s - 1, y + s * 0.25), (pole + w, y + s * 0.5)], fill=fill)
        d.rectangle([pole - w, y + s - w, pole + 2 * w, y + s - 1], fill=fill)
    else:  # straight
        cx = x + s / 2
        d.rectangle([cx - w / 2, y + head - 1, cx + w / 2 - 1, y + s - 1], fill=fill)
        d.polygon([(cx, y), (cx - head * 0.75, y + head), (cx + head * 0.75, y + head)], fill=fill)


def status_dot(d, x, y, ok: bool):
    if ok:
        d.ellipse([x, y, x + 6, y + 6], fill=BLACK)
    else:
        d.ellipse([x, y, x + 6, y + 6], outline=BLACK)


def check_mark(d, x, y, ok: bool, fill=BLACK):
    draw_icon(d, "check" if ok else "cross", x, y, fill)


def band_glyph(d, key: str, x, y, fill=BLACK) -> int:
    """Wifi arcs with the band number (2.4 / 5 / 6) or the Bluetooth rune; returns width."""
    if key == "ble":
        draw_icon(d, "bt", x, y - 2, fill)
        return 7
    draw_icon(d, "wifi_s", x, y, fill)
    return 9


# ------------------------------------------------------------------- formatting

def fmt_dist(m: Optional[float], units: str = "km") -> str:
    if m is None:
        return "--"
    if units == "mi":
        ft = m * 3.28084
        return "%dft" % (round(ft / 10.0) * 10) if ft < 1000 else "%.1fmi" % (m / 1609.344)
    if m < 1000:
        return "%dm" % (int(round(m / 10.0)) * 10 if m >= 100 else int(round(m)))
    return "%.1fkm" % (m / 1000.0)


def fmt_duration(s: Optional[float]) -> str:
    if s is None:
        return "--"
    s = int(s)
    h, m, sec = s // 3600, (s % 3600) // 60, s % 60
    return "%d:%02d:%02d" % (h, m, sec) if h else "%d:%02d" % (m, sec)


def fmt_pace(sec_per_km: Optional[float], units: str = "km") -> str:
    if not sec_per_km or sec_per_km <= 0 or sec_per_km > 3600:
        return "--"
    p = sec_per_km * (1.609344 if units == "mi" else 1.0)
    return "%d'%02d\"" % (int(p) // 60, int(p) % 60)


def fmt_heading(h: Optional[float]) -> str:
    if h is None:
        return "---°"
    return "%d° %s" % (int(round(h)) % 360, compass_point(h))


def _split_unit(s: str) -> Tuple[str, str]:
    """'120m' -> ('120', 'm'), '1.2km' -> ('1.2', 'km'), '--' -> ('--', '')."""
    i = len(s)
    while i > 0 and s[i - 1].isalpha():
        i -= 1
    return s[:i], s[i:]


# ------------------------------------------------------------------- header

def draw_header(d, m: ScreenModel, page: Optional[str] = None):
    d.rectangle([0, 0, W - 1, HEADER_H - 1], fill=BLACK)
    ptext(d, 2, 3, m.clock, fill=WHITE)
    # satellites
    sat_icon(d, 36, 2)
    n = str(m.sats_used) if (m.fix >= 2 or m.sats_used) else "-"
    ptext(d, 47, 3, n, fill=WHITE)
    # phone link
    draw_icon(d, "phone", 62, 2, WHITE)
    if m.phone:
        draw_icon(d, "waves", 69, 2, WHITE)
    else:
        draw_icon(d, "x5", 69, 6, WHITE)
    # battery: percentage right-aligned, icon left of it (hidden with no battery backend)
    if m.battery_shown:
        pct = "--" if m.battery is None else str(m.battery)
        pw = ptext(d, W - 2, 3, pct, fill=WHITE, align="r")
        bx = W - 2 - pw - 17
        battery_icon(d, bx, 2, m.battery, m.charging)
    else:
        bx = W - 2
    # page dots between the link glyph and the battery
    if page in PAGE_ORDER:
        x0 = 75 + max(0, (bx - 75 - 19) // 2)
        for i, p in enumerate(PAGE_ORDER):
            x = x0 + i * 5
            if p == page:
                d.rectangle([x, 4, x + 3, 7], fill=WHITE)
            else:
                d.rectangle([x + 1, 5, x + 2, 6], fill=WHITE)


# ------------------------------------------------------------------- compass

SWEEP_LEAD, SWEEP_SPAN = 40.0, 70.0  # radar sweep: leading edge (screen deg) and trail length


def _sweep_density(t: float) -> int:
    # t = 0 at the trailing end, 1 at the leading edge: fade in toward the edge
    return 1 if t < 0.45 else (2 if t < 0.8 else 4)


def page_compass(d, m: ScreenModel):
    cx, cy, r = 61, 71, 48
    heading = m.heading
    rose_rot = -(heading or 0.0)
    if m.scanning:
        dither_sector(d, cx, cy, 6, r - 6, SWEEP_LEAD - SWEEP_SPAN, SWEEP_LEAD, _sweep_density)
        (ex, ey), = rot([(0, -(r - 6))], SWEEP_LEAD, cx, cy)
        d.line([(cx, cy), (ex, ey)], fill=BLACK)
    # double ring + dotted range ring
    d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=BLACK, width=2)
    d.ellipse([cx - r + 4, cy - r + 4, cx + r - 4, cy + r - 4], outline=BLACK)
    dotted_circle(d, cx, cy, 20, 4)
    # ticks: every 10 deg short, every 30 deg long and heavy
    for k in range(36):
        a = k * 10 + rose_rot
        if k % 9 == 0:
            continue  # cardinals get their letters instead
        if k % 3 == 0:
            d.line(rot([(0, -(r - 5)), (0, -(r - 12))], a, cx, cy), fill=BLACK, width=2)
        else:
            d.line(rot([(0, -(r - 5)), (0, -(r - 8))], a, cx, cy), fill=BLACK)
    # cardinal letters with white halos; N in a black disc
    f = font("cond", 13)
    for name, a in (("N", 0), ("E", 90), ("S", 180), ("W", 270)):
        (tx, ty), = rot([(0, -(r - 13))], a + rose_rot, cx, cy)
        if name == "N":
            d.ellipse([tx - 8, ty - 8, tx + 8, ty + 8], fill=WHITE)
            d.ellipse([tx - 7, ty - 7, tx + 7, ty + 7], fill=BLACK)
            d.text((tx, ty + 1), "N", font=f, fill=WHITE, anchor="mm")
        else:
            d.text((tx, ty + 1), name, font=f, fill=BLACK, anchor="mm", stroke_width=2, stroke_fill=WHITE)
            d.text((tx, ty + 1), name, font=f, fill=BLACK, anchor="mm")
    # lubber index: the direction the scanner faces
    d.polygon([(54, 14), (68, 14), (61, 23)], fill=WHITE)
    d.polygon([(55, 14), (67, 14), (61, 21)], fill=BLACK)
    # bearing arrow to the next turn: solid with a notch, white halo
    if m.bearing_to_turn is not None:
        a = m.bearing_to_turn - (heading or 0.0)
        d.polygon(rot([(0, -41), (13, -3), (0, -9), (-13, -3)], a, cx, cy), fill=WHITE)
        d.line(rot([(0, -10), (0, 23)], a, cx, cy), fill=WHITE, width=7)
        d.polygon(rot([(0, -37), (10, -6), (0, -13), (-10, -6)], a, cx, cy), fill=BLACK)
        d.line(rot([(0, -12), (0, 21)], a, cx, cy), fill=BLACK, width=3)
        (tx, ty), = rot([(0, 21)], a, cx, cy)
        d.ellipse([tx - 3, ty - 3, tx + 3, ty + 3], fill=WHITE, outline=BLACK)
    d.ellipse([cx - 4, cy - 4, cx + 4, cy + 4], fill=BLACK)
    d.point((cx, cy), fill=WHITE)
    if heading is None:
        d.rectangle([cx - 20, cy + 9, cx + 20, cy + 20], fill=WHITE)
        ptext(d, cx, cy + 11, "NO HDG", align="c")

    # heading readout in a black pill
    d.rounded_rectangle([3, 124, W - 4, 147], radius=11, fill=BLACK)
    hs = fmt_heading(heading)
    big(d, 61, 144, hs, 23, 100, fill=WHITE, anchor="ms")

    # position
    if m.has_fix:
        ptext(d, 4, 153, "POSITION")
        ptext(d, W - 4, 153, "±%dm" % int(round(m.acc or 0)), align="r")
        ptext(d, 4, 165, format_ddm(m.lat, True), "px8")
        ptext(d, 4, 179, format_ddm(m.lon, False), "px8")
    elif m.phone_pos is not None:
        ptext(d, 4, 153, "PHONE POS")
        if m.phone_acc is not None:
            ptext(d, W - 4, 153, "±%dm" % int(round(m.phone_acc)), align="r")
        ptext(d, 4, 165, format_ddm(m.phone_pos[0], True), "px8")
        ptext(d, 4, 179, format_ddm(m.phone_pos[1], False), "px8")
    elif m.lite:
        ptext(d, 4, 153, "POSITION")
        draw_icon(d, "phone", 6, 172, BLACK)
        big(d, 18, 182, "PHONE GPS", 16, 100)
    else:
        ptext(d, 4, 153, "POSITION")
        draw_icon(d, "warn", 14, 170, BLACK)
        big(d, 32, 182, "NO FIX", 18, 80)
    # bottom cells
    cell(d, 1, 196, 59, H - 2)
    cell(d, 62, 196, W - 2, H - 2)
    ptext(d, 5, 200, "TO TURN")
    ptext(d, 66, 200, "NETS")
    if m.dist_to_turn is not None:
        num, unit = _split_unit(fmt_dist(m.dist_to_turn, m.units))
        w = big(d, 5, 230, num, 22, 50 - px_w(unit))
        ptext(d, 6 + w, 222, unit)
        turn_icon(d, 4, 235, 11, m.turn_dir)
        ptext(d, 17, 237, clip_px(m.turn_street or "", 40))
    else:
        big(d, 5, 230, "--", 22, 50)
        ptext(d, 5, 237, "no route")
    big(d, 66, 230, str(m.nets_total), 22, 50)
    if m.new_nets is not None:
        ptext(d, 66, 237, clip_px("+%d new" % m.new_nets, 52))
    else:
        draw_icon(d, "wifi_s", 66, 237)
        ptext(d, 77, 237, clip_px(str(m.wifi_total), 40))


# ------------------------------------------------------------------- map

MAP_TOP, MAP_BOTTOM = HEADER_H + 1, 172


def _project(center, m_per_px, w, h, cy_frac=0.5):
    cx, cy = w / 2.0, h * cy_frac

    def p(ll):
        e, n = to_local_m(center, ll)
        return (cx + e / m_per_px, cy - n / m_per_px)
    return p


def _pattern_line(d, pts, on: float, off: float, width: int, phase: float = 0.0, fill=BLACK):
    """Polyline with a dash pattern that carries across vertices."""
    period = on + off
    t = phase
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        seg = math.hypot(x1 - x0, y1 - y0)
        if seg < 1e-6:
            continue
        s = 0.0
        while s < seg:
            pos = t % period
            if pos < on:
                run = min(on - pos, seg - s)
                a, b = s / seg, (s + run) / seg
                p0 = (x0 + (x1 - x0) * a, y0 + (y1 - y0) * a)
                p1 = (x0 + (x1 - x0) * b, y0 + (y1 - y0) * b)
                if run < 0.6:
                    d.point(p0, fill=fill)
                else:
                    d.line([p0, p1], fill=fill, width=width)
            else:
                run = min(period - pos, seg - s)
            s += run
            t += run


def _dotted(d, pts, gap: float = 3.0):
    period = gap
    t = 0.0
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        seg = math.hypot(x1 - x0, y1 - y0)
        s = (period - t % period) % period
        while s <= seg:
            a = s / seg if seg else 0
            d.point((round(x0 + (x1 - x0) * a), round(y0 + (y1 - y0) * a)), fill=BLACK)
            s += period
        t += seg


def _arrowheads(d, pts, every: float = 34.0, size: float = 5.0):
    """Small solid chevrons along a polyline, pointing along it."""
    t = every * 0.6
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        seg = math.hypot(x1 - x0, y1 - y0)
        if seg < 1e-6:
            continue
        ux, uy = (x1 - x0) / seg, (y1 - y0) / seg
        while t <= seg:
            px, py = x0 + ux * t, y0 + uy * t
            a = math.degrees(math.atan2(ux, -uy))
            d.polygon(rot([(0, -size - 1.5), (size + 1.5, size + 1), (-size - 1.5, size + 1)], a, px, py), fill=WHITE)
            d.polygon(rot([(0, -size), (size, size - 0.5), (0, size / 2.5), (-size, size - 0.5)], a, px, py),
                      fill=BLACK)
            t += every
        t -= seg


def _nice_scale(m_per_px: float) -> int:
    for v in (20, 50, 100, 200, 500, 1000, 2000):
        if v / m_per_px >= 25:
            return v
    return 5000


def _jitter(key: int, n: int = 6) -> Tuple[int, int]:
    # deterministic small offset so networks found at the same spot do not stack
    a = (key * 137.508) % 360
    rr = 3 + (key * 7) % n
    return int(round(rr * math.sin(math.radians(a)))), int(round(-rr * math.cos(math.radians(a))))


def page_map(d, m: ScreenModel, im: Image.Image):
    mw, mh = W, MAP_BOTTOM - MAP_TOP
    center = (m.lat, m.lon) if m.has_fix else (m.phone_pos or m.last_pos)
    if center is not None:
        layer = Image.new("1", (mw, mh), WHITE)
        md = ImageDraw.Draw(layer)
        md.fontmode = "1"
        proj = _project(center, m.map_m_per_px, mw, mh)
        for line in m.fresh:  # fresh ground: thin dashes
            if len(line) >= 2:
                _pattern_line(md, [proj(p) for p in line], 2, 3, 1)
        for line in m.scanned:  # already scanned: solid and thick
            if len(line) >= 2:
                md.line([proj(p) for p in line], fill=BLACK, width=5, joint="curve")
        if len(m.track) >= 2:
            md.line([proj(p) for p in m.track], fill=BLACK, width=5, joint="curve")
        if len(m.route_points) >= 2:  # route: white casing, thick dashes, chevrons
            pts = [proj(p) for p in m.route_points]
            md.line(pts, fill=WHITE, width=7, joint="curve")
            _pattern_line(md, pts, 6, 3, 3)
            _arrowheads(md, pts)
        if m.turn_pos is not None:
            tx, ty = proj(m.turn_pos)
            md.ellipse([tx - 5, ty - 5, tx + 5, ty + 5], fill=WHITE, outline=BLACK, width=2)
            md.ellipse([tx - 1, ty - 1, tx + 1, ty + 1], fill=BLACK)
        cx, cy = mw / 2.0, mh / 2.0
        # networks found in the last minute or so: open = new this run, filled = seen before
        for i, (ll, is_new) in enumerate(m.recent_nets[-40:]):
            x, y = proj(ll)
            jx, jy = _jitter(i + 1)
            x, y = int(round(x + jx)), int(round(y + jy))
            md.ellipse([x - 3, y - 3, x + 3, y + 3], fill=WHITE)
            if is_new:
                md.ellipse([x - 2, y - 2, x + 2, y + 2], outline=BLACK)
            else:
                md.ellipse([x - 2, y - 2, x + 2, y + 2], fill=BLACK)
        # heading cone (sparse dither), then the puck
        if m.heading is not None:
            dither_sector(md, cx, cy, 11, 30, m.heading - 24, m.heading + 24, lambda t: 2)
        md.ellipse([cx - 10, cy - 10, cx + 10, cy + 10], fill=WHITE, outline=BLACK)
        if m.heading is None:
            md.ellipse([cx - 4, cy - 4, cx + 4, cy + 4], fill=BLACK)
        else:
            md.polygon(rot([(0, -8), (6, 6), (0, 2), (-6, 6)], m.heading, cx, cy), fill=BLACK)
        if not m.has_fix and m.phone_pos is not None:
            md.rounded_rectangle([mw / 2 - 30, 5, mw / 2 + 30, 20], radius=7, fill=BLACK)
            draw_icon(md, "phone", mw / 2 - 25, 8, WHITE)
            ptext(md, mw / 2 + 6, 9, "PHONE", fill=WHITE, align="c")
        elif not m.has_fix:
            md.rounded_rectangle([mw / 2 - 30, 5, mw / 2 + 30, 20], radius=7, fill=BLACK)
            draw_icon(md, "warn", mw / 2 - 25, 8, WHITE)
            ptext(md, mw / 2 + 6, 9, "NO FIX", fill=WHITE, align="c")
        im.paste(layer, (0, MAP_TOP))
    else:
        mid = (MAP_TOP + MAP_BOTTOM) // 2
        for rr in (14, 28, 42):
            dotted_circle(d, 61, mid - 4, rr, 4)
        draw_icon(d, "phone" if m.lite else "sat", 57, mid - 9, BLACK)
        hw = 46 if m.lite else 34
        d.rounded_rectangle([61 - hw, mid + 12, 61 + hw, mid + 30], radius=8, fill=BLACK)
        big(d, 61, mid + 27, "PHONE GPS" if m.lite else "NO FIX", 15, 2 * hw - 10, fill=WHITE, anchor="ms")
        d.rectangle([61 - 48, mid + 34, 61 + 48, mid + 45], fill=WHITE)
        ptext(d, 61, mid + 36, "waiting for phone" if m.lite else "waiting for GPS", align="c")
    # north arrow (half-filled, classic) in a small card
    d.rounded_rectangle([1, MAP_TOP + 1, 15, MAP_TOP + 24], radius=3, fill=WHITE, outline=BLACK)
    nx, ny = 8, MAP_TOP + 3
    d.polygon([(nx, ny), (nx - 4, ny + 10), (nx, ny + 8)], fill=BLACK)
    d.polygon([(nx, ny), (nx + 4, ny + 10), (nx, ny + 8)], outline=BLACK)
    ptext(d, nx - 2, MAP_TOP + 15, "N", "px")
    # scale bar: alternating segments with end ticks
    sv = _nice_scale(m.map_m_per_px)
    px = int(round(sv / m.map_m_per_px))
    px -= px % 4
    x1 = W - 5
    x0 = x1 - px
    sl = ("%dm" % sv) if sv < 1000 else ("%dkm" % (sv // 1000))
    d.rounded_rectangle([x0 - 4, MAP_BOTTOM - 21, x1 + 3, MAP_BOTTOM - 2], radius=3, fill=WHITE, outline=BLACK)
    ptext(d, (x0 + x1) // 2 + 1, MAP_BOTTOM - 18, sl, align="c")
    by = MAP_BOTTOM - 7
    d.rectangle([x0, by, x1, by + 2], outline=BLACK)
    q = px // 4
    for i in (0, 2):
        d.rectangle([x0 + i * q, by, x0 + (i + 1) * q, by + 2], fill=BLACK)
    for xx in (x0, x0 + 2 * q, x1):
        d.line([(xx, by - 2), (xx, by + 2)], fill=BLACK)

    hline(d, MAP_BOTTOM, 2)
    # next turn panel: big white glyph on a black tile
    d.rounded_rectangle([2, 177, 37, 212], radius=5, fill=BLACK)
    if m.dist_to_turn is not None:
        turn_icon(d, 6, 181, 27, m.turn_dir, fill=WHITE)
        ptext(d, 42, 177, "NEXT TURN")
        num, unit = _split_unit(fmt_dist(m.dist_to_turn, m.units))
        w = big(d, 42, 203, num, 21, 66 - px_w(unit))
        ptext(d, 44 + w, 195, unit)
        ptext(d, 42, 205, clip_px(m.turn_street or "", W - 44))
    else:
        draw_icon(d, "flag", 16, 189, WHITE)
        ptext(d, 42, 177, "NEXT TURN")
        big(d, 42, 201, "no route", 15, 76)
        ptext(d, 42, 205, "plan on phone")
    # bottom cells
    cell(d, 1, 217, 59, H - 2)
    cell(d, 62, 217, W - 2, H - 2)
    ptext(d, 5, 221, "FRESH")
    ptext(d, 66, 221, "NETS")
    fs = "--" if m.fresh_pct is None else "%d%%" % round(m.fresh_pct * 100)
    big(d, 5, 245, fs, 18, 50)
    big(d, 66, 245, str(m.nets_total), 18, 50)


# ------------------------------------------------------------------- trip

def trip_field(key: str, m: ScreenModel) -> Tuple[str, str, str]:
    """(label, value, unit-line) for one trip-computer field."""
    km = m.units != "mi"
    if key == "dist":
        v = m.dist_m / (1000.0 if km else 1609.344)
        return "DISTANCE", "%.2f" % v, "km" if km else "mi"
    if key == "time":
        return "TIME", fmt_duration(m.moving_s), ""
    if key == "pace":
        return "PACE /%s" % ("km" if km else "mi"), fmt_pace(m.pace_s_per_km, m.units), ""
    if key == "hr":
        return "HEART", "--" if m.hr is None else str(m.hr), "bpm" if m.hr is not None else ""
    if key == "elev":
        if m.alt is None or not m.has_fix:
            return "ELEVATION", "--", ""
        return "ELEVATION", ("%dm" % round(m.alt)) if km else ("%dft" % round(m.alt * 3.28084)), ""
    if key == "heading":
        return "HEADING", "---" if m.heading is None else "%d°" % (round(m.heading) % 360), ""
    if key == "wifi":
        return "WIFI", str(m.wifi_total), ""
    if key == "ble":
        return "BLE", str(m.counts.get("ble", 0)), ""
    if key == "new":
        return "NEW", "--" if m.new_nets is None else "+%d" % m.new_nets, ""
    if key == "fresh":
        return "FRESH", "--" if m.fresh_pct is None else "%d%%" % round(m.fresh_pct * 100), ""
    if key == "speed":
        if m.speed is None:
            return "SPEED", "--", ""
        return "SPEED", "%.1f" % (m.speed * (3.6 if km else 2.23694)), "km/h" if km else "mph"
    if key == "sats":
        return "SATS", str(m.sats_used), ""
    if key == "bat":
        return "BATTERY", "--" if m.battery is None else "%d%%" % m.battery, ""
    if key == "acc":
        return "ACCURACY", "--" if m.acc is None or not m.has_fix else "±%dm" % round(m.acc), ""
    if key == "rows":
        return "LOG ROWS", str(m.rows), ""
    if key == "clock":
        return "CLOCK", m.clock, ""
    if key == "nets":
        return "NETS", str(m.nets_total), ""
    if key in ("2.4", "5", "6"):
        return "%s GHZ" % key, str(m.counts.get(key, 0)), ""
    return key.upper()[:9], "--", ""


# icon shown in front of a trip label (only where label + icon fit the cell)
_TRIP_ICONS = {"wifi": "wifi_s", "2.4": "wifi_s", "5": "wifi_s", "6": "wifi_s", "ble": "bt", "sats": "sat",
               "hr": "heart", "time": "clock", "new": "wifi_s", "nets": "wifi_s"}


_SHORT_LABELS = {"ELEVATION": "ELEV"}


def _value_unit(val: str, unit: str) -> Tuple[str, str]:
    """Pull trailing unit letters out of a value so they render small ('162m' -> '162', 'm')."""
    if unit or not val or val[0] not in "+-±0123456789":
        return val, unit
    num, u = _split_unit(val)
    if u and num:
        return num, u
    return val, unit


def page_trip(d, m: ScreenModel):
    fields = (list(m.fields) + ["nets"] * 10)[:10]
    top0, rh, gap = HEADER_H + 2, 45, 2
    for i, key in enumerate(fields):
        col, row = i % 2, i // 2
        x0 = 1 if col == 0 else 62
        x1 = 59 if col == 0 else W - 2
        y0 = top0 + row * (rh + gap)
        y1 = y0 + rh - 1
        cell(d, x0, y0, x1, y1)
        lab, val, unit = trip_field(key, m)
        lx = x0 + 4
        ic = _TRIP_ICONS.get(key)
        if key in ("2.4", "5", "6"):
            lab = "%s GHz" % key if px_w(key + " GHz") + 11 <= x1 - lx - 2 else key + "G"
        if ic:
            iw, ih = icon_size(ic)
            draw_icon(d, ic, lx, y0 + 4 + (8 - ih) // 2 if ih <= 8 else y0 + 3, BLACK)
            lx += iw + 3
        if px_w(lab) > x1 - lx - 2:
            lab = _SHORT_LABELS.get(lab, lab)
        ptext(d, lx, y0 + 4, clip_px(lab, x1 - lx - 2))
        v, u = _value_unit(val, unit)
        avail = x1 - x0 - 8
        uw = px_w(u) + 2 if u else 0
        f = fit(d, v, "cond", 26, avail - uw, 13)
        if text_w(d, v, f) + uw > avail:  # unit does not fit beside: drop it to the corner
            f = fit(d, v, "cond", 26, avail, 13)
            d.text((x0 + 4, y0 + 36), v, font=f, fill=BLACK, anchor="ls")
            if u:
                ptext(d, x1 - 3, y0 + 36, u, align="r")
        else:
            d.text((x0 + 4, y0 + 36), v, font=f, fill=BLACK, anchor="ls")
            if u:
                ptext(d, x0 + 5 + text_w(d, v, f), y0 + 28, u)


# ------------------------------------------------------------------- satellites

def page_sats(d, m: ScreenModel):
    cx, cy, r = 61, 67, 48
    # sky plot: horizon ring, 30/60 deg elevation rings, dotted cross
    d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=BLACK, width=2)
    dotted_circle(d, cx, cy, 32, 3)
    dotted_circle(d, cx, cy, 16, 3)
    for k in range(-r + 3, r - 2, 3):
        d.point([(cx + k, cy), (cx, cy + k)], fill=BLACK)
    for k in range(12):
        d.line(rot([(0, -r), (0, -r + 4)], k * 30, cx, cy), fill=BLACK)
    for s, a in (("N", 0), ("E", 90), ("S", 180), ("W", 270)):
        (tx, ty), = rot([(0, -r + 8)], a, cx, cy)
        d.rectangle([tx - 4, ty - 5, tx + 4, ty + 4], fill=WHITE)
        ptext(d, tx - 2, ty - 4, s, "px")
    f5 = font("px5")
    for s in m.sats:
        rr = r * (90.0 - max(0.0, min(90.0, s.el))) / 90.0
        x = int(round(cx + rr * math.sin(math.radians(s.az))))
        y = int(round(cy - rr * math.cos(math.radians(s.az))))
        prn = s.prn if s.prn is not None and 0 < s.prn < 100 else None
        rad = 6 if prn is not None else 4
        if s.used:
            d.ellipse([x - rad - 1, y - rad - 1, x + rad + 1, y + rad + 1], fill=WHITE)
            d.ellipse([x - rad, y - rad, x + rad, y + rad], fill=BLACK)
        else:
            d.ellipse([x - rad - 1, y - rad - 1, x + rad + 1, y + rad + 1], fill=WHITE)
            d.ellipse([x - rad, y - rad, x + rad, y + rad], fill=WHITE, outline=BLACK)
        if prn is not None:
            t = str(prn)
            tw = len(t) * 5 - 1
            d.text((x - tw // 2, y - 4), t, font=f5, fill=WHITE if s.used else BLACK, anchor="la")
    if m.lite and not m.sats:
        d.rectangle([cx - 26, cy - 6, cx + 26, cy + 6], fill=WHITE)
        ptext(d, cx, cy - 4, "NO GPS RX", align="c")
    if m.has_fix:
        line = "%dD FIX ±%dm·%d/%d" % (3 if m.fix >= 3 else 2, round(m.acc or 0), m.sats_used, len(m.sats))
    elif m.lite:
        line = "PHONE FIX" if m.phone_pos is not None else "GPS VIA PHONE"
    else:
        line = "NO FIX · %d/%d SATS" % (m.sats_used, len(m.sats))
    d.rounded_rectangle([2, 119, W - 3, 131], radius=6, fill=BLACK)
    ptext(d, 61, 121, clip_px(line, W - 10), fill=WHITE, align="c")

    ptext(d, 4, 136, "LAST SCAN")
    ptext(d, W - 4, 136, "NETS", align="r")
    rows = (("2.4", "2.4"), ("5", "5"), ("6", "6"), ("", "ble"))
    peak = max([m.last_scan.get(k, 0) for _, k in rows] + [1])
    nseg, seg_w = 12, 4
    for i, (name, key) in enumerate(rows):
        y = 149 + i * 17
        n = m.last_scan.get(key, 0)
        band_glyph(d, key, 3, y + 1)
        if name:
            ptext(d, 14, y + 1, name)
        else:
            ptext(d, 12, y + 1, "BLE")
        lit = 0 if not n else max(1, int(round(nseg * n / float(peak))))
        mx = 34
        for k in range(nseg):
            sx = mx + k * (seg_w + 1)
            if k < lit:
                d.rectangle([sx, y, sx + seg_w - 1, y + 8], fill=BLACK)
            else:
                d.rectangle([sx, y + 7, sx + seg_w - 1, y + 8], fill=BLACK)
        ptext(d, W - 3, y, clip_px(str(n), 24, "px8"), "px8", align="r")
    hline(d, 220, 2)
    # status chips: solid = OK, outlined + crossed = problem
    chips = (("antenna", "6E", m.adapter_ok), ("phone", "PHONE", m.phone), ("log", "LOG", m.log_ok))
    if m.lite:  # no 6E stick on a lite build: nothing to warn about
        chips = chips[1:]
    x = 2
    y0, y1 = 227, 244
    for ic, name, ok in chips:
        iw, ih = icon_size(ic)
        w = 4 + iw + 3 + px_w(name) + 4
        fg = WHITE if ok else BLACK
        if ok:
            d.rounded_rectangle([x, y0, x + w - 1, y1], radius=4, fill=BLACK)
        else:
            d.rounded_rectangle([x, y0, x + w - 1, y1], radius=4, outline=BLACK)
        if ok:
            draw_icon(d, ic, x + 4, y0 + (y1 - y0 + 1 - ih) // 2, fg)
        else:  # a cross in place of the device glyph
            draw_icon(d, "cross", x + 4 + (iw - 6) // 2, y0 + 6, fg)
        ptext(d, x + 4 + iw + 3, y0 + 5, name, fill=fg)
        x += w + 3


# ------------------------------------------------------------------- overlays

def _arrow_tri(d, x, y, direction, fill=BLACK):
    if direction == "left":
        d.polygon([(x, y + 3), (x + 4, y), (x + 4, y + 6)], fill=fill)
    else:
        d.polygon([(x + 4, y + 3), (x, y), (x, y + 6)], fill=fill)


def page_menu(d, m: ScreenModel):
    ptext(d, 61, 21, "MENU", "px8", align="c")
    hline(d, 36)
    for i, item in enumerate(m.menu or []):
        y = 43 + i * 25
        if i == m.menu_index:
            d.rounded_rectangle([2, y, W - 3, y + 20], radius=10, fill=BLACK)
            _arrow_tri(d, 9, y + 7, "right", WHITE)
            ptext(d, 18, y + 5, clip_px(item, W - 26, "px8"), "px8", fill=WHITE)
        else:
            d.rounded_rectangle([2, y, W - 3, y + 20], radius=10, outline=BLACK)
            ptext(d, 18, y + 5, clip_px(item, W - 26, "px8"), "px8")
    hline(d, 209)
    _arrow_tri(d, 6, 215, "left")
    _arrow_tri(d, 13, 215, "right")
    ptext(d, 22, 214, "move")
    ptext(d, 6, 226, "tap  choose")
    ptext(d, 6, 238, "long close")


def page_calibrate(d, m: ScreenModel):
    ptext(d, 61, 24, "COMPASS", "px8", align="c")
    ptext(d, 61, 40, "CALIBRATION", align="c")
    # figure-8 with direction chevrons
    d.ellipse([22, 66, 61, 112], outline=BLACK, width=3)
    d.ellipse([61, 66, 100, 112], outline=BLACK, width=3)
    for (x, y), a in (((41, 66), 90), ((80, 112), 90), ((80, 66), 270), ((41, 112), 270)):
        d.polygon(rot([(0, -5), (5, 4), (-5, 4)], a, x, y), fill=BLACK)
    d.ellipse([56, 84, 66, 94], fill=WHITE, outline=BLACK, width=2)
    for i, s in enumerate(("Turn the scanner", "through a slow", "figure-8, all", "directions.")):
        ptext(d, 61, 130 + i * 13, s, align="c")
    d.rounded_rectangle([26, 196, 96, 228], radius=16, fill=BLACK)
    big(d, 61, 222, "%ds" % (m.calibrating_s or 0), 24, 60, fill=WHITE, anchor="ms")
    ptext(d, 61, 236, "long: done", align="c")


# ------------------------------------------------------------------- logo, splash, summary

def _runner(d, cx, cy, s, fill):
    """Running figure (the app icon's), centred near (cx, cy); s ~ 1.0 for a 40 px figure."""
    def P(x, y):
        return (cx + x * s, cy + y * s)
    w = max(2, int(round(4.2 * s)))
    d.ellipse([P(1.5, -17.5), P(8.5, -10.5)], fill=fill)
    d.line([P(1, -8), P(-3, 4)], fill=fill, width=w + 1, joint="curve")             # torso
    d.line([P(-9, -2), P(-4, -8), P(1, -8), P(6, -2), P(11, -3)], fill=fill, width=w, joint="curve")  # arms
    d.line([P(-3, 4), P(5, 8), P(1, 16)], fill=fill, width=w, joint="curve")          # front leg
    d.line([P(-3, 4), P(-7, 12), P(-15, 15)], fill=fill, width=w, joint="curve")      # back leg


def draw_logo(d, cx, cy, r):
    """1-bit WarWalker icon: black disc, white radar rings, sweep, blips and runner."""
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=BLACK)
    rw = max(2, r // 12)
    d.ellipse([cx - r + 3, cy - r + 3, cx + r - 3, cy + r - 3], outline=WHITE, width=rw)
    for f in (0.62, 0.34):
        rr = r * f
        d.ellipse([cx - rr, cy - rr, cx + rr, cy + rr], outline=WHITE)
    for k in range(-int(r) + 6, int(r) - 5, 2):
        d.point([(cx + k, cy), (cx, cy + k)], fill=WHITE)
    lead = 58.0
    dither_sector(d, cx, cy, r * 0.12, r - 3 - rw, lead - 55, lead, lambda t: 2 if t < 0.6 else 4, fill=WHITE)
    (ex, ey), = rot([(0, -(r - 3 - rw))], lead, cx, cy)
    d.line([(cx, cy), (ex, ey)], fill=WHITE, width=max(1, r // 30))
    for (bx, by), filled in (((-0.6, -0.2), True), ((0.5, -0.66), True), ((0.6, 0.3), False),
                             ((-0.3, 0.62), False)):
        x, y = cx + bx * r, cy + by * r
        br = max(2, r * 0.08)
        if filled:
            d.ellipse([x - br, y - br, x + br, y + br], fill=WHITE)
        else:
            d.ellipse([x - br, y - br, x + br, y + br], outline=WHITE, width=max(1, int(br // 2)))
    d.ellipse([cx - r * 0.3, cy - r * 0.42, cx + r * 0.3, cy + r * 0.38], fill=BLACK)
    _runner(d, cx, cy, r / 42.0, WHITE)


def _mini_logo(d, cx, cy, fill=WHITE):
    """9 px radius radar mark for the summary header (white on black)."""
    d.ellipse([cx - 9, cy - 9, cx + 9, cy + 9], outline=fill, width=2)
    d.ellipse([cx - 4, cy - 4, cx + 4, cy + 4], outline=fill)
    d.line([(cx, cy), (cx + 6, cy - 4)], fill=fill, width=2)
    d.rectangle([cx - 5, cy + 2, cx - 4, cy + 3], fill=fill)


def render_splash(version: str = "", flip: bool = False) -> Image.Image:
    """Boot splash: logo, wordmark, version."""
    im, d = new_canvas()
    draw_logo(d, 61, 86, 52)
    big(d, 61, 172, "WARWALKER", 21, 116, anchor="ms")
    ptext(d, 61, 179, "SCANNER", align="c")
    hline(d, 196, 1, 30, 92)
    if version:
        ptext(d, 61, 204, "v" + version, align="c")
    ptext(d, 61, 228, "starting radios", align="c")
    return im.rotate(180) if flip else im


def render_summary(summary: Optional[Dict], flip: bool = False) -> Image.Image:
    """Shown after shutdown: the e-ink keeps it with no power."""
    im, d = new_canvas()
    d.rectangle([0, 0, W - 1, 24], fill=BLACK)
    _mini_logo(d, 12, 12)
    big(d, 26, 18, "WARWALKER", 15, 92, fill=WHITE, anchor="ls")
    if not summary:
        ptext(d, 4, 32, "LAST RUN")
        draw_logo(d, 61, 110, 30)
        ptext(d, 61, 150, "no runs yet", "px8", align="c")
    else:
        started = summary.get("started") or 0
        ended = summary.get("ended") or started
        ptext(d, 4, 31, "LAST RUN")
        ptext(d, W - 4, 31, time.strftime("%H:%M", time.localtime(started / 1000.0)), align="r")
        ptext(d, 4, 43, time.strftime("%a %Y-%m-%d", time.localtime(started / 1000.0)), "px8")
        counts = summary.get("counts", {})
        total = sum(counts.get(k, 0) for k in ("2.4", "5", "6", "ble"))
        big(d, 61, 99, str(total), 44, 114, anchor="ms")
        ptext(d, 61, 104, "NETWORKS", align="c")
        # band breakdown: glyph, count, proportional bar
        peak = max([counts.get(k, 0) for k in ("2.4", "5", "6", "ble")] + [1])
        for i, (name, key) in enumerate((("2.4", "2.4"), ("5", "5"), ("6", "6"), ("BLE", "ble"))):
            y = 119 + i * 13
            band_glyph(d, key, 3, y + 1)
            ptext(d, 14 if key != "ble" else 12, y + 1, name)
            n = counts.get(key, 0)
            bw = int(round(40 * n / float(peak))) if n else 0
            if bw:
                d.rectangle([40, y + 2, 40 + bw, y + 7], fill=BLACK)
            d.line([(40, y + 8), (80, y + 8)], fill=BLACK)
            ptext(d, W - 4, y + 1, str(n), align="r")
        # distance / time cells
        cell(d, 1, 173, 59, 207)
        cell(d, 62, 173, W - 2, 207)
        draw_icon(d, "steps", 5, 176)
        ptext(d, 18, 177, "DIST")
        dist = "%.2f" % ((summary.get("dist_m") or 0) / 1000.0)
        w = big(d, 5, 203, dist, 19, 38)
        ptext(d, 7 + w, 196, "km")
        draw_icon(d, "clock", 66, 176)
        ptext(d, 78, 177, "TIME")
        big(d, 66, 203, fmt_duration(max(0, (ended - started) / 1000.0)), 19, 50)
        draw_icon(d, "log", 4, 213)
        ptext(d, 16, 214, "LOG ROWS")
        ptext(d, W - 4, 214, str(summary.get("rows", 0)), align="r")
    d.rounded_rectangle([2, 225, W - 3, 248], radius=6, outline=BLACK)
    ptext(d, 61, 228, "Powered off", align="c")
    ptext(d, 61, 238, "upload from phone", align="c")
    return im.rotate(180) if flip else im


PAGE_FUNCS: Dict[str, Callable] = {
    "compass": page_compass, "map": page_map, "trip": page_trip, "sats": page_sats,
}


def render(m: ScreenModel, page: str) -> Image.Image:
    """Render one page (or the menu / calibration overlay if active) to a 122x250 1-bit image."""
    im, d = new_canvas()
    overlay = m.calibrating_s is not None or bool(m.menu)
    draw_header(d, m, None if overlay else (page if page in PAGE_FUNCS else "compass"))
    if m.calibrating_s is not None:
        page_calibrate(d, m)
    elif m.menu:
        page_menu(d, m)
    elif page == "map":
        page_map(d, m, im)
    else:
        PAGE_FUNCS.get(page, page_compass)(d, m)
    return im.rotate(180) if m.flip else im
