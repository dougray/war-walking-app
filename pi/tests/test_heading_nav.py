import math

from warwalker_scanner.compass import Calibration, Compass, raw_heading, resolve_heading
from warwalker_scanner.geo import bearing_deg, compass_point, destination, format_ddm, haversine_m
from warwalker_scanner.nav import PageController, RouteTracker


def test_resolve_prefers_calibrated_compass():
    assert resolve_heading(90.0, True, 180.0, 3.0, None) == (90.0, "compass")


def test_resolve_falls_back_to_gps_course_when_moving():
    assert resolve_heading(None, False, 312.0, 2.8, None) == (312.0, "gps")
    # uncalibrated compass loses to the GPS course while moving
    assert resolve_heading(10.0, False, 312.0, 2.8, None) == (312.0, "gps")


def test_resolve_standing_still():
    assert resolve_heading(None, False, 312.0, 0.2, 200.0) == (200.0, "last")
    assert resolve_heading(None, False, None, None, None) == (None, "none")
    assert resolve_heading(10.0, False, 312.0, 0.2, None) == (10.0, "compass")


def test_raw_heading_and_calibration():
    assert round(raw_heading(1, 0)) == 0
    assert round(raw_heading(0, 1)) == 90
    assert round(raw_heading(-1, 0)) == 180
    assert round(raw_heading(1, 0, declination=2.5, mount_offset=-10)) == 352
    # samples on a circle offset by a hard-iron bias (100, -50), squashed in y
    samples = [(100 + 300 * math.cos(a / 10), -50 + 200 * math.sin(a / 10), 0) for a in range(63)]
    cal = Calibration.from_samples(samples)
    assert abs(cal.off_x - 100) < 2 and abs(cal.off_y + 50) < 2
    x, y = cal.apply((100, -50 + 200, 0))  # pointing "east" in raw terms
    assert round(raw_heading(x, y)) == 90


def test_calibration_persisted(tmp_path):
    p = str(tmp_path / "cal.json")
    Calibration(1, 2, 1.1, 0.9, True).save(p)
    c = Calibration.load(p)
    assert (c.off_x, c.off_y, c.valid) == (1, 2, True)
    assert not Calibration.load(str(tmp_path / "missing.json")).valid


def test_compass_absent():
    c = Compass(None, "/nonexistent/cal.json")
    assert not c.present and c.poll() is None


def test_geo_helpers():
    a = (30.2672, -97.7431)
    b = destination(a, 90, 1000)
    assert abs(haversine_m(a, b) - 1000) < 0.5
    assert abs(bearing_deg(a, b) - 90) < 0.1
    assert compass_point(312) == "NW" and compass_point(359) == "N" and compass_point(100) == "E"
    assert format_ddm(30.27903, True) == "N 30°16.742'"
    assert format_ddm(-97.73863, False) == "W097°44.318'"


def _route():
    start = (30.2672, -97.7431)
    t1 = destination(start, 0, 300)
    t2 = destination(t1, 90, 300)
    rt = RouteTracker()
    rt.set_route("r", [list(start), list(t1), list(t2)],
                 [{"lat": t1[0], "lon": t1[1], "dir": "right", "street": "Elm St"},
                  {"lat": t2[0], "lon": t2[1], "dir": "arrive", "street": ""}])
    return start, t1, t2, rt


def test_route_tracker_advances():
    start, t1, t2, rt = _route()
    assert rt.next_turn.street == "Elm St"
    assert abs(rt.distance_to_turn(start) - 300) < 1
    assert abs(rt.bearing_to_turn(start)) < 0.5 or abs(rt.bearing_to_turn(start) - 360) < 0.5
    assert not rt.update(destination(start, 0, 200))
    assert rt.update(destination(start, 0, 290))
    assert rt.next_turn.dir == "arrive"


def test_page_auto_jump_and_return(tmp_path):
    pc = PageController(str(tmp_path / "ui.json"))
    pc.next()  # map
    pc.next()  # trip
    assert pc.page == "trip"
    assert pc.on_route_progress(0, 400) == "trip"
    assert pc.on_route_progress(0, 149) == "map"
    assert pc.on_route_progress(0, 60) == "map"
    assert pc.on_route_progress(1, 290) == "trip"  # turn passed -> back
    # remembered across restarts
    assert PageController(str(tmp_path / "ui.json")).page == "trip"


def test_page_auto_jump_cancelled_by_user(tmp_path):
    pc = PageController(None)
    pc.on_route_progress(0, 100)
    assert pc.page == "map"
    pc.next()
    assert pc.page == "trip"
    assert pc.on_route_progress(1, 500) == "trip"
    # no repeated jump for the same turn after the user left the map
    pc2 = PageController(None)
    pc2.on_route_progress(0, 100)
    pc2.prev()
    assert pc2.on_route_progress(0, 90) == "compass"


def test_page_cycle():
    pc = PageController(None)
    assert [pc.next() for _ in range(4)] == ["map", "trip", "sats", "compass"]
    assert pc.prev() == "sats"
