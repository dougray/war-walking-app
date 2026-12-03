import calendar
import os
import time

from warwalker_scanner.csvlog import CSV_COLUMNS, WigleCsvWriter, csv_safe, format_row, wigle_time


def test_csv_safe():
    assert csv_safe("Home") == "Home"
    assert csv_safe("a,b") == '"a,b"'
    assert csv_safe('say "hi"') == '"say ""hi"""'
    assert csv_safe("two\nlines") == '"two\nlines"'
    assert csv_safe("") == ""


def test_wigle_time_is_utc():
    # WiGLE's CSV spec: FirstSeen "assumes UTC" (api.wigle.net/csvFormat.html)
    ts = calendar.timegm((2026, 11, 6, 14, 15, 2, 0, 0, 0)) * 1000
    assert wigle_time(ts) == "2026-11-06 14:15:02"


def test_format_row_matches_android_layout():
    ts = calendar.timegm((2026, 11, 6, 8, 15, 2, 0, 0, 0)) * 1000
    row = format_row("aa:bb:cc:dd:ee:ff", "Bob's, \"Net\"", "[WPA2-PSK-CCMP][ESS]", ts, 36, -67,
                     30.27903, -97.73863, 162.0, 4.0, "WIFI")
    assert row == ('aa:bb:cc:dd:ee:ff,"Bob\'s, ""Net""",[WPA2-PSK-CCMP][ESS],2026-11-06 08:15:02,'
                   '36,,-67,30.27903,-97.73863,162.0,4.0,,,WIFI\n')


def test_rows_match_the_shared_wigle_16_example():
    """Rows from docs/protocol/wigle-csv.md's example file, byte for byte."""
    ts = calendar.timegm((2026, 11, 6, 14, 30, 0, 0, 0, 0)) * 1000
    assert format_row("a0:b1:c2:d3:e4:f7", "HomeNet-6E", "[RSN-SAE-CCMP][ESS]", ts, 1, -71,
                      30.2672, -97.7431, 151.2, 4.5, "WIFI", freq=5955) == (
        "a0:b1:c2:d3:e4:f7,HomeNet-6E,[RSN-SAE-CCMP][ESS],2026-11-06 14:30:00,1,5955,-71,"
        "30.2672,-97.7431,151.2,4.5,,,WIFI\n")
    assert format_row("f4:5c:89:aa:bb:cc", "Demo Watch", "Misc [LE]", ts + 2000, None, -64,
                      30.2672, -97.7431, 151.2, 4.5, "BLE", mfr=76) == (
        "f4:5c:89:aa:bb:cc,Demo Watch,Misc [LE],2026-11-06 14:30:02,,,-64,"
        "30.2672,-97.7431,151.2,4.5,,76,BLE\n")
    assert format_row("c0:ff:ee:00:00:01", "", "Misc [LE]", ts + 2000, None, -90,
                      30.2672, -97.7431, 151.2, 4.5, "BLE", mfr=None).endswith(",-90,30.2672,-97.7431,151.2,4.5,,,BLE\n")
    assert CSV_COLUMNS == ("MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,"
                           "CurrentLongitude,AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type")


def test_older_format_file_is_kept_aside(tmp_path):
    p = str(tmp_path / "WigleWifi_x.csv")
    open(p, "w").write("WigleWifi-1.4,appRelease=0\nMAC,SSID\nrow\n")
    w = WigleCsvWriter(p)
    w.close()
    assert open(p).readline().startswith("WigleWifi-1.6,")
    assert os.path.exists(str(tmp_path / "WigleWifi_x.old-format.csv"))


def test_writer_header_rows_and_skips_unlocated(tmp_path):
    p = str(tmp_path / "WigleWifi_x.csv")
    w = WigleCsvWriter(p)
    assert w.write("aa:bb:cc:dd:ee:ff", "", "[ESS]", 1793975400123, 6, -50, 30.1, -97.2, None, None)
    assert not w.write("11:22:33:44:55:66", "Fitbit", "[BLE]", 1793975400123, 0, -80, None, None, None, None, "BLE")
    w.close()
    lines = open(p, encoding="utf-8").read().splitlines()
    assert lines[0].startswith("WigleWifi-1.6,appRelease=")
    assert "model=" in lines[0] and "brand=" in lines[0]
    assert lines[0].endswith(",star=Sol,body=3,subBody=0")
    assert lines[0].count(",") == 10
    assert lines[1] == CSV_COLUMNS
    assert lines[2].endswith(",6,,-50,30.1,-97.2,0.0,0.0,,,WIFI")
    assert lines[2].split(",")[1] == ""  # hidden SSID stays empty
    assert len(lines) == 3 and w.rows == 1


def test_writer_reopen_appends_without_second_header(tmp_path):
    p = str(tmp_path / "s.csv")
    w = WigleCsvWriter(p)
    w.write("aa:bb:cc:dd:ee:ff", "x", "[ESS]", 0, 1, -1, 1.0, 2.0, 3.0, 4.0)
    w.close()
    w2 = WigleCsvWriter(p)
    assert w2.rows == 1
    w2.write("aa:bb:cc:dd:ee:fe", "y", "[ESS]", 0, 1, -1, 1.0, 2.0, 3.0, 4.0)
    w2.close()
    text = open(p).read()
    assert text.count("WigleWifi-1.6") == 1 and len(text.splitlines()) == 4
