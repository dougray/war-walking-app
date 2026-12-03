import os

import pytest
from PIL import Image

from warwalker_scanner.model import ScreenModel
from warwalker_scanner.pages import (H, W, fmt_dist, fmt_duration, fmt_pace, render, render_splash, render_summary,
                                     trip_field)
from warwalker_scanner.render import demo_model, nofix_model, write_demo

PAGES = ["compass", "map", "trip", "sats"]


def black(im):
    # histogram, not getdata(): getdata is deprecated in Pillow 13, gone in 14
    return im.convert("L").histogram()[0]


@pytest.mark.parametrize("page", PAGES)
@pytest.mark.parametrize("variant", ["demo", "nofix", "empty"])
def test_pages_are_122x250_1bit_and_drawn(page, variant):
    m = {"demo": demo_model, "nofix": nofix_model, "empty": ScreenModel}[variant]()
    im = render(m, page)
    assert im.size == (W, H) == (122, 250)
    assert im.mode == "1"
    assert black(im) > 400  # header + content
    assert im.getpixel((60, 5)) == 0 or im.getpixel((0, 0)) == 0  # black header bar


def test_pages_differ():
    m = demo_model()
    datas = [bytes(render(m, p).tobytes()) for p in PAGES]
    assert len(set(datas)) == 4


def test_flip_is_180_rotation():
    m = demo_model()
    a = render(m, "compass")
    m.flip = True
    b = render(m, "compass")
    assert b.tobytes() == a.rotate(180).tobytes()


def test_overlays_and_summary():
    m = demo_model()
    m.menu = ["Flip screen", "Close"]
    assert render(m, "trip").tobytes() != render(demo_model(), "trip").tobytes()
    m2 = demo_model()
    m2.calibrating_s = 5
    assert render(m2, "map").size == (122, 250)
    s = render_summary({"started": 0, "ended": 1000, "rows": 3, "counts": {"2.4": 1}, "dist_m": 10})
    assert s.size == (122, 250) and s.mode == "1"
    assert render_summary(None).size == (122, 250)


def test_long_values_do_not_crash():
    m = demo_model()
    m.turn_street = "Martin Luther King Jr Boulevard Frontage Road"
    m.counts = {"2.4": 123456, "5": 99999, "6": 9999, "ble": 99999}
    m.moving_s = 4 * 3600 + 59
    for p in PAGES:
        render(m, p)


def test_formatters():
    assert fmt_dist(120) == "120m" and fmt_dist(1234) == "1.2km" and fmt_dist(None) == "--"
    assert fmt_dist(30, "mi") == "100ft" and fmt_dist(3218, "mi") == "2.0mi"
    assert fmt_duration(1457) == "24:17" and fmt_duration(3723) == "1:02:03"
    assert fmt_pace(352) == "5'52\"" and fmt_pace(None) == "--"


def test_trip_fields_configurable():
    m = demo_model()
    assert trip_field("dist", m) == ("DISTANCE", "3.41", "km")
    assert trip_field("hr", m)[1] == "152"
    assert trip_field("fresh", m)[1] == "71%"
    assert trip_field("new", m)[1] == "+38"
    m.units = "mi"
    assert trip_field("dist", m) == ("DISTANCE", "2.12", "mi")
    assert trip_field("pace", m)[0] == "PACE /mi"
    m.fields = ["bat", "sats"]
    assert render(m, "trip").size == (122, 250)


def test_demo_writer(tmp_path):
    paths = write_demo(str(tmp_path))
    names = {os.path.basename(p) for p in paths}
    for n in ["compass", "map", "trip", "sats", "compass-flipped", "compass-nofix", "map-nofix",
              "trip-nofix", "sats-nofix", "menu", "calibrate", "shutdown", "splash"]:
        assert n + ".png" in names
    for p in paths:
        im = Image.open(p)
        assert im.size == (122, 250)


def test_splash_and_radar_extras():
    im = render_splash("0.1.0")
    assert im.size == (W, H) and im.mode == "1" and black(im) > 1000
    assert render_splash("0.1.0", flip=True).tobytes() == im.rotate(180).tobytes()
    m = demo_model()
    assert m.recent_nets and m.scanning
    with_extras = render(m, "map").tobytes()
    m.recent_nets, m.scanning = [], False
    assert render(m, "map").tobytes() != with_extras
    assert render(m, "compass").tobytes() != render(demo_model(), "compass").tobytes()  # sweep off


def test_contact_sheet(tmp_path):
    paths = write_demo(str(tmp_path), scale=3)
    sheet = [p for p in paths if p.endswith("contact-sheet.png")]
    assert sheet and Image.open(sheet[0]).size[0] > 122 * 3 * 4
