import asyncio

import pytest

from conftest import fixture_text
from warwalker_scanner.wifi import (WifiScanner, band_for_freq, freq_to_channel, parse_iw_scan,
                                    unescape_ssid)
from warwalker_scanner.sim import format_iw_bss


@pytest.fixture
def wlan1():
    return {b.bssid: b for b in parse_iw_scan(fixture_text("iw_scan_wlan1.txt"))}


def test_parses_every_bss(wlan1):
    assert len(wlan1) == 10


@pytest.mark.parametrize("freq,ch,band", [
    (2412, 1, "2.4"), (2437, 6, "2.4"), (2472, 13, "2.4"), (2484, 14, "2.4"),
    (5180, 36, "5"), (5500, 100, "5"), (5745, 149, "5"), (5885, 177, "5"),
    (5935, 2, "6"), (5955, 1, "6"), (6135, 37, "6"), (6415, 93, "6"), (7115, 233, "6"),
])
def test_freq_to_channel(freq, ch, band):
    assert freq_to_channel(freq) == ch
    assert band_for_freq(freq) == band


def test_six_ghz_bss(wlan1):
    b = wlan1["92:4a:12:9c:33:6d"]
    assert b.freq == 6135 and b.channel == 37 and b.band == "6"
    assert b.ssid == "Casa 6E"
    assert b.auth == "[WPA3-SAE-CCMP][ESS]"
    assert b.rssi == -74


def test_hidden_ssid_nul_bytes(wlan1):
    b = wlan1["f0:9f:c2:7d:00:1b"]
    assert b.ssid == ""
    assert b.auth == "[WPA2-PSK-CCMP][ESS]"


def test_hidden_ssid_empty(wlan1):
    b = wlan1["6c:cd:d6:44:21:91"]
    assert b.ssid == "" and b.freq == 5500 and b.channel == 100


def test_open_network(wlan1):
    b = wlan1["a4:2b:b0:5e:11:02"]
    assert b.auth == "[ESS]" and b.ssid == "HEB-Guest" and b.channel == 6 and b.rssi == -48


def test_wpa2_psk_with_wps_and_associated_marker(wlan1):
    b = wlan1["3c:37:86:aa:10:4f"]
    assert b.auth == "[WPA2-PSK-CCMP][ESS][WPS]"
    assert b.ssid == "NETGEAR42"


def test_transition_mode(wlan1):
    assert wlan1["f0:9f:c2:7d:00:1a"].auth == "[WPA2-PSK-CCMP][WPA3-SAE-CCMP][ESS]"


def test_wep(wlan1):
    assert wlan1["00:1d:7e:01:02:03"].auth == "[WEP][ESS]"


def test_wpa_plus_rsn_mixed(wlan1):
    b = wlan1["d8:47:32:9e:5c:01"]
    assert b.auth == "[WPA-PSK-TKIP+CCMP][WPA2-PSK-CCMP][ESS]"
    assert b.ssid == 'Bob\'s "Fast", WiFi'


def test_enterprise_and_escaped_utf8(wlan1):
    b = wlan1["6c:cd:d6:44:21:90"]
    assert b.auth == "[WPA2-EAP-CCMP][ESS]"
    assert b.ssid == "Café\\Latte "  # \xc3\xa9 -> é, \x5c -> backslash, trailing \x20 -> space


def test_last_seen_age_parsed(wlan1):
    assert wlan1["b8:27:eb:00:00:99"].age_ms == 42000
    assert wlan1["a4:2b:b0:5e:11:02"].age_ms == 180


def test_unescape_ssid():
    assert unescape_ssid("") == ""
    assert unescape_ssid("\\x00\\x00") == ""
    assert unescape_ssid("a\\x20b") == "a b"
    assert unescape_ssid("\\xe2\\x98\\x95 Coffee") == "☕ Coffee"


def test_wlan0_fixture():
    res = parse_iw_scan(fixture_text("iw_scan_wlan0.txt"))
    assert [b.channel for b in res] == [6, 1, 4]
    assert all(b.band == "2.4" for b in res)


def test_garbage_and_empty_input():
    assert parse_iw_scan("") == []
    assert parse_iw_scan("command failed: Device or resource busy (-16)\n") == []


def test_fake_iw_roundtrip():
    text = format_iw_bss("wlan1", "aa:bb:cc:dd:ee:ff", " lead,\"q\" ", 5955, -70, "wpa3")
    (b,) = parse_iw_scan(text)
    assert b.ssid == ' lead,"q" ' and b.channel == 1 and b.band == "6"
    assert b.auth == "[WPA3-SAE-CCMP][ESS]"


def test_scanner_filters_stale_and_bands():
    text = fixture_text("iw_scan_wlan1.txt")

    async def runner(iface):
        return text

    s = WifiScanner("wlan1", runner=runner, max_age_ms=15000, bands={"5", "6"})
    res = asyncio.run(s.scan_once())
    bssids = {b.bssid for b in res}
    assert "b8:27:eb:00:00:99" not in bssids  # stale (42 s) and 2.4
    assert all(b.band in ("5", "6") for b in res)
    assert s.last_counts == {"5": 4, "6": 1}


def test_network_down_brings_the_interface_up_then_scans():
    """Finding 1: wlan1 is NM-unmanaged, so after boot / re-plug it is DOWN and
    iw fails with -100 until the scanner runs `ip link set wlan1 up`."""
    state = {"up": False}
    ups = []

    async def runner(iface):
        if not state["up"]:
            raise RuntimeError("iw scan on %s failed: command failed: Network is down (-100)" % iface)
        return fixture_text("iw_scan_wlan1.txt")

    async def link_up(iface):
        ups.append(iface)
        state["up"] = True
        return True

    async def go():
        sc = WifiScanner("wlan1", runner=runner, present=lambda i: True, link_up=link_up,
                         interval=0.01, max_age_ms=10 ** 9)
        got = []

        def on_results(iface, results):
            got.append(len(results))
            sc.stop()
        await asyncio.wait_for(sc.run(on_results), 5)
        return sc, got
    sc, got = asyncio.run(go())
    assert ups == ["wlan1"] and got and got[0] > 0 and sc.ok


def test_other_errors_do_not_touch_the_link():
    ups = []
    calls = {"n": 0}

    async def runner(iface):
        calls["n"] += 1
        raise RuntimeError("command failed: Device or resource busy (-16)")

    async def link_up(iface):
        ups.append(iface)
        return True

    async def go():
        sc = WifiScanner("wlan1", runner=runner, present=lambda i: True, link_up=link_up, interval=0.01)
        t = asyncio.ensure_future(sc.run(lambda *a: None))
        await asyncio.sleep(0.3)
        sc.stop()
        t.cancel()
    asyncio.run(go())
    assert ups == [] and calls["n"] >= 1
