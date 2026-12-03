"""Render pages to PNG on any machine.

    python -m warwalker_scanner.render --demo out/

writes compass/map/trip/sats (+ flipped, + a no-fix/disconnected variant,
+ menu, calibration, boot splash and shutdown-summary screens) as 122x250 1-bit PNGs.
Add --scale 3 for enlarged copies that are easier to look at.
"""

import argparse
import math
import os
import time
from typing import List, Tuple

from PIL import Image, ImageDraw

from .geo import EARTH_R
from .model import ScreenModel, SkySat
from . import __version__
from .pages import font, render, render_splash, render_summary

ORIGIN = (30.27903, -97.73863)  # downtown Austin


def _ll(east_m: float, north_m: float, origin=ORIGIN) -> Tuple[float, float]:
    lat = origin[0] + math.degrees(north_m / EARTH_R)
    lon = origin[1] + math.degrees(east_m / (EARTH_R * math.cos(math.radians(origin[0]))))
    return (lat, lon)


def _line(*pts) -> List[Tuple[float, float]]:
    return [_ll(e, n) for e, n in pts]


def demo_model() -> ScreenModel:
    """The mockup's numbers: 08:42, 9 sats, 78 %, heading 312, 120 m to Elm St ..."""
    pos = _ll(0, 0)
    m = ScreenModel(clock="08:42", battery=78, charging=False, fix=3, lat=pos[0], lon=pos[1],
                    alt=162.0, acc=4.0, speed=2.8, sats_used=9, heading=312.0, heading_src="compass")
    m.last_pos = pos
    sky = [(340, 55), (60, 66), (250, 70), (165, 50), (120, 40), (290, 75), (45, 30), (300, 35),
           (200, 80), (0, 5), (100, 12)]
    prns = [12, 25, 5, 29, 18, 2, 31, 14, 20, 7, 22]
    m.sats = [SkySat(az, el, i < 9, prns[i]) for i, (az, el) in enumerate(sky)]
    # A grid like the mockup: scanned (thick), fresh (dotted), route (dashed)
    m.scanned = [_line((-100, -160), (-100, 150), (180, 150)), _line((-100, 0), (180, 0))]
    m.fresh = [_line((0, 150), (0, -160), (-170, -160)), _line((180, 150), (180, -160), (0, -160)),
               _line((-170, 150), (-100, 150)), _line((-170, 150), (-170, -160))]
    m.route_points = _line((0, 0), (0, -160), (180, -160), (180, 150))
    m.turn_pos = _ll(0, -120)
    m.turn_dir, m.turn_street = "right", "Elm St"
    m.dist_to_turn, m.bearing_to_turn = 120.0, 0.0  # set below
    m.bearing_to_turn = 180.0 + 160.0  # arrow ~28 deg right of the lubber line at heading 312
    m.counts = {"2.4": 201, "5": 148, "6": 9, "ble": 54}
    m.last_scan = {"2.4": 31, "5": 23, "6": 2, "ble": 9}
    m.new_nets, m.fresh_pct = 38, 0.71
    m.dist_m, m.moving_s, m.pace_s_per_km, m.hr = 3410.0, 1457.0, 352.0, 152
    m.rows = 1203
    m.adapter_ok, m.phone, m.log_ok = True, True, True
    m.scanning = True
    m.track = _line((-100, -60), (-100, 0), (-40, 0), (0, 0))
    m.recent_nets = [(_ll(e, n), new) for e, n, new in (
        (-8, 4, True), (-14, -3, False), (-30, 2, True), (-36, -4, False), (-52, 3, False), (-60, -2, True),
        (-75, 4, False), (-100, -20, False), (-96, -36, True))]
    return m


def nofix_model() -> ScreenModel:
    """Cold start indoors: no fix, no phone, no 6E adapter, no route."""
    m = ScreenModel(clock="06:05", battery=12, charging=True, fix=1, sats_used=2, heading=None)
    m.sats = [SkySat(80, 20, True, 9), SkySat(200, 45, True, 17), SkySat(310, 10, False, 30)]
    m.counts = {"2.4": 14, "5": 0, "6": 0, "ble": 6}
    m.last_scan = {"2.4": 14, "5": 0, "6": 0, "ble": 6}
    m.adapter_ok, m.phone, m.log_ok = False, False, True
    m.fields = ["dist", "time", "speed", "sats", "bat", "acc", "wifi", "ble", "rows", "clock"]
    return m


def write_demo(out_dir: str, scale: int = 1) -> List[str]:
    os.makedirs(out_dir, exist_ok=True)
    written = []

    def save(im: Image.Image, name: str) -> None:
        path = os.path.join(out_dir, name + ".png")
        im.save(path, optimize=True)
        written.append(path)
        if scale > 1:
            big = im.convert("L").resize((im.width * scale, im.height * scale), Image.NEAREST)
            p2 = os.path.join(out_dir, name + "@%dx.png" % scale)
            big.save(p2, optimize=True)
            written.append(p2)

    m = demo_model()
    for page in ("compass", "map", "trip", "sats"):
        save(render(m, page), page)
    m.flip = True
    save(render(m, "compass"), "compass-flipped")
    n = nofix_model()
    for page in ("compass", "map", "trip", "sats"):
        save(render(n, page), page + "-nofix")
    menu = demo_model()
    menu.menu, menu.menu_index = ["Flip screen", "Calibrate", "End session", "Shut down", "Close"], 1
    save(render(menu, "compass"), "menu")
    cal = demo_model()
    cal.calibrating_s = 14
    save(render(cal, "compass"), "calibrate")
    save(render_splash(__version__), "splash")
    now = int(time.mktime((2026, 11, 6, 8, 15, 2, 0, 0, -1)) * 1000)
    save(render_summary({"session": "2026-11-06T08-15-02", "started": now, "ended": now + 1457000,
                         "rows": 1203, "counts": {"2.4": 201, "5": 148, "6": 9, "ble": 54},
                         "dist_m": 3410.0, "file": "WigleWifi_2026-11-06T08-15-02.csv"}), "shutdown")
    if scale > 1:
        names = [os.path.splitext(os.path.basename(p))[0] for p in written if p.endswith(".png") and "@" not in p]
        path = os.path.join(out_dir, "contact-sheet.png")
        contact_sheet([Image.open(os.path.join(out_dir, n + ".png")) for n in names], names, scale).save(
            path, optimize=True)
        written.append(path)
    return written


SHEET_ORDER = ["splash", "compass", "map", "trip", "sats", "compass-nofix", "map-nofix", "trip-nofix",
               "sats-nofix", "compass-flipped", "menu", "calibrate", "shutdown"]


def contact_sheet(images: List[Image.Image], names: List[str], scale: int = 3, cols: int = 5) -> Image.Image:
    """All screens enlarged on one grey sheet, with captions, in SHEET_ORDER."""
    pairs = sorted(zip(names, images), key=lambda p: SHEET_ORDER.index(p[0]) if p[0] in SHEET_ORDER else 99)
    tw, th = 122 * scale, 250 * scale
    pad, cap = 24, 28
    rows = (len(pairs) + cols - 1) // cols
    sheet = Image.new("L", (pad + cols * (tw + pad), pad + rows * (th + cap + pad)), 200)
    d = ImageDraw.Draw(sheet)
    d.fontmode = "1"
    for i, (name, im) in enumerate(pairs):
        x = pad + (i % cols) * (tw + pad)
        y = pad + (i // cols) * (th + cap + pad)
        d.rectangle([x - 2, y - 2, x + tw + 1, y + th + 1], fill=60)
        sheet.paste(im.convert("L").resize((tw, th), Image.NEAREST), (x, y))
        d.text((x, y + th + 6), name, font=font("cond", 22), fill=30)
    return sheet


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="python -m warwalker_scanner.render")
    ap.add_argument("--demo", metavar="OUT_DIR", required=True, help="write demo PNGs here")
    ap.add_argument("--scale", type=int, default=1, help="also write N-times enlarged copies")
    args = ap.parse_args(argv)
    for p in write_demo(args.demo, args.scale):
        print(p)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
