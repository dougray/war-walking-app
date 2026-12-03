"""gpsd / PiSugar parsing and the display refresh policy."""
import asyncio

from warwalker_scanner.display import NullDisplay, RefreshPolicy
from warwalker_scanner.gps import GpsState, apply_report, parse_iso_ms
from warwalker_scanner.pisugar import parse_bool, parse_percent, parse_reply

from PIL import Image


def test_gpsd_tpv_3d():
    st = GpsState()
    apply_report(st, {"class": "TPV", "mode": 3, "lat": 30.27903, "lon": -97.73863, "altMSL": 162.0,
                      "alt": 140.0, "epx": 3.1, "epy": 4.0, "speed": 2.8, "track": 312.0,
                      "time": "2026-11-06T14:15:02.123Z"})
    assert st.has_fix and st.fix == 3 and st.alt == 162.0 and st.acc == 4.0
    assert st.speed == 2.8 and st.course == 312.0
    import calendar
    assert st.time_ms == calendar.timegm((2026, 11, 6, 14, 15, 2, 0, 0, 0)) * 1000 + 123


def test_gpsd_eph_preferred_and_2d_has_no_alt():
    st = GpsState()
    apply_report(st, {"class": "TPV", "mode": 2, "lat": 1.0, "lon": 2.0, "alt": 5.0, "eph": 7.5, "epx": 1, "epy": 1})
    assert st.acc == 7.5 and st.alt is None and st.fix == 2


def test_gpsd_no_fix_clears_position():
    st = GpsState()
    apply_report(st, {"class": "TPV", "mode": 3, "lat": 1.0, "lon": 2.0})
    apply_report(st, {"class": "TPV", "mode": 1})
    assert not st.has_fix and st.lat is None
    assert st.to_status()["fix"] == 0 and st.to_status()["lat"] is None


def test_gpsd_sky():
    st = GpsState()
    apply_report(st, {"class": "SKY", "hdop": 0.9, "satellites": [
        {"PRN": 5, "az": 40.0, "el": 60.0, "ss": 38, "used": True, "gnssid": 0},
        {"PRN": 70, "az": 200.0, "el": 15.0, "ss": 20, "used": False, "gnssid": 6},
        {"PRN": 9, "az": 0, "el": -5, "used": False},
    ]})
    assert st.hdop == 0.9 and len(st.sats) == 2 and st.sats_used == 1
    assert st.sats[1].gnss == "GL"
    apply_report(st, {"class": "TPV", "mode": 3, "lat": 1.0, "lon": 2.0, "alt": 3.0, "eph": 4.0})
    s = st.to_status()
    assert set(s) == {"fix", "sats", "lat", "lon", "alt", "acc", "hdop", "speed", "course"}
    assert s["sats"] == 1


def test_parse_iso_ms():
    assert parse_iso_ms("1970-01-01T00:00:01.5Z") == 1500
    assert parse_iso_ms("2026-11-06T14:15:02.123456789Z") % 1000 == 123
    assert parse_iso_ms("garbage") is None


def test_pisugar_parsing():
    assert parse_reply("battery: 78.21\n") == ("battery", "78.21")
    assert parse_reply("single\n") == ("single", None)
    assert parse_percent("78.6") == 79 and parse_percent("101") == 100 and parse_percent(None) is None
    assert parse_bool("true") and not parse_bool("false")


def test_refresh_policy():
    p = RefreshPolicy(5, 180)
    assert p.decide(0, True) == "full"
    p.done("full", 0)
    assert p.decide(2, True) is None          # too soon for a partial
    assert p.decide(2, True, urgent=True) == "partial"  # button press
    assert p.decide(5, False) is None          # unchanged image
    assert p.decide(5, True) == "partial"
    p.done("partial", 5)
    assert p.decide(180, False) == "full"      # anti-ghosting full refresh


def test_display_counts_refreshes():
    d = NullDisplay(partial_every=5, full_every=180)
    a = Image.new("1", (122, 250), 1)
    b = a.copy()
    b.putpixel((3, 3), 0)
    assert d.show(a, now=0) == "full"
    assert d.show(a, now=6) is None
    assert d.show(b, now=6) == "partial"
    assert d.refreshes == {"full": 1, "partial": 1}


def test_ble_scanner_kwargs_follow_bleak_api():
    from warwalker_scanner.ble import scanner_kwargs
    assert scanner_kwargs("hci0", "0.22.3") == {"adapter": "hci0"}
    assert scanner_kwargs("hci0", "2.1.1") == {"adapter": "hci0"}
    assert scanner_kwargs("hci1", "3.1.0") == {"bluez": {"adapter": "hci1"}}
    assert scanner_kwargs("hci0", "dev") == {"adapter": "hci0"}
