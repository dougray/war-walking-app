"""Lite profile (reflashed pwnagotchi: onboard radios, no GPS/compass), battery
backends (PiSugar / UPS-Lite / none) and Waveshare 2.13" V2 / V3 / V4 selection."""
import asyncio
import os
import types

import pytest

from warwalker_scanner import battery, hardware, protocol
from warwalker_scanner.__main__ import build_sim, fake_phone
from warwalker_scanner.app import App
from warwalker_scanner.battery import UpsLite, parse_soc, parse_vcell, soc_percent
from warwalker_scanner.config import Config
from warwalker_scanner.display import (EpdDisplay, EpdPanel, load_saved_model, normalize_model, resolve_epd_model,
                                       save_model)
from warwalker_scanner.display import test_pattern as pattern
from warwalker_scanner.model import ScreenModel
from warwalker_scanner.pages import H, W, render
from warwalker_scanner.pisugar import PiSugar

PAGES = ["compass", "map", "trip", "sats"]


def run(coro):
    return asyncio.run(coro)


# ------------------------------------------------------------------ fakes

class FakeBus:
    """smbus2.SMBus stand-in: ACKs at `present`, serves 2-byte registers."""

    def __init__(self, present=(), regs=None):
        self.present = set(present)
        self.regs = regs or {}
        self.writes = []

    def __call__(self, bus_num):  # used as the factory too
        return self

    def read_byte(self, addr):
        if addr not in self.present:
            raise OSError(121, "Remote I/O error")
        return 0

    def read_i2c_block_data(self, addr, reg, n):
        if addr not in self.present:
            raise OSError(121, "Remote I/O error")
        return self.regs[reg][:n]

    def write_i2c_block_data(self, addr, reg, data):
        self.writes.append((addr, reg, list(data)))

    def close(self):
        pass


class FakePin:
    def __init__(self, value):
        self.value = value


# ------------------------------------------------------------------ profile

def _usb(root, vid, pid):
    d = root / ("1-1.%s" % pid)
    d.mkdir(parents=True)
    (d / "idVendor").write_text(vid + "\n")
    (d / "idProduct").write_text(pid + "\n")


def test_profile_explicit_wins(tmp_path):
    assert hardware.resolve_profile("lite", usb_root=str(tmp_path)) == "lite"
    assert hardware.resolve_profile("FULL", usb_root=str(tmp_path)) == "full"


def test_profile_auto_detects_stick_compass_or_nothing(tmp_path):
    usb, net = tmp_path / "usb", tmp_path / "net"
    usb.mkdir()
    net.mkdir()
    kw = dict(usb_root=str(usb), net_root=str(net), smbus_factory=FakeBus())
    assert hardware.resolve_profile("auto", **kw) == "lite"          # pwnagotchi: nothing extra
    kw["smbus_factory"] = FakeBus(present={0x0D})
    assert hardware.resolve_profile("auto", **kw) == "full"          # BN-880 compass
    kw["smbus_factory"] = FakeBus()
    _usb(usb, "0846", "9060")                                         # NETGEAR A8000
    assert hardware.resolve_profile("auto", **kw) == "full"


def test_apply_profile_lite_keeps_only_wlan0():
    cfg = Config()
    hardware.apply_profile(cfg, "lite")
    assert cfg.wifi_ifaces == {"wlan0": ["2.4"]}
    assert cfg.scan_interval >= 2.0
    cfg = Config(wifi_ifaces={"wlan1": None})
    hardware.apply_profile(cfg, "lite")
    assert cfg.wifi_ifaces == {"wlan0": ["2.4"]}
    full = Config()
    hardware.apply_profile(full, "full")
    assert full.wifi_ifaces == Config().wifi_ifaces


def test_low_power_on_single_core_only():
    cfg = Config()
    assert hardware.apply_low_power(cfg, ncpu=1)
    assert cfg.partial_every == 10.0 and cfg.scan_interval == 2.0
    cfg = Config()
    assert not hardware.apply_low_power(cfg, ncpu=4)
    assert cfg.partial_every == 5.0
    cfg = Config(low_power="off")
    assert not hardware.apply_low_power(cfg, ncpu=1)
    cfg = Config(low_power="on")
    assert hardware.apply_low_power(cfg, ncpu=4)


@pytest.mark.parametrize("model,slug", [
    ("Raspberry Pi Zero W Rev 1.1", "pi-zero-w"),
    ("Raspberry Pi Zero 2 W Rev 1.0", "pi-zero-2w"),
    ("Raspberry Pi 3 Model B Plus Rev 1.3", "pi-3b"),
    ("", "pi-zero-2w"),
])
def test_model_slug(model, slug):
    assert hardware.model_slug(model) == slug


def test_pi_model_strips_nul(tmp_path):
    p = tmp_path / "model"
    p.write_bytes(b"Raspberry Pi Zero W Rev 1.1\x00")
    assert hardware.pi_model(str(p)) == "Raspberry Pi Zero W Rev 1.1"


# ------------------------------------------------------------------ battery

def test_max17040_parsing():
    assert parse_vcell(0xD0, 0x00) == pytest.approx(4.16, abs=0.001)    # 0xD00 * 1.25 mV
    assert parse_vcell(0xC8, 0x50) == pytest.approx((0xC85 * 1.25) / 1000, abs=0.001)
    assert parse_soc(0x4E, 0x40) == pytest.approx(78.25)
    assert soc_percent(0x4E, 0x40) == 78
    assert soc_percent(0x66, 0x00) == 100   # MAX17048 reads a bit over 100 when full
    assert soc_percent(0x00, 0x00) == 0


@pytest.mark.parametrize("present,server,expect", [
    ((), True, "pisugar"),            # pisugar-server installed
    ((0x57, 0x68), False, "pisugar"), # PiSugar 3
    ((0x75, 0x32), False, "pisugar"), # PiSugar 2
    ((0x36,), False, "upslite"),      # UPS-Lite
    ((), False, "none"),
])
def test_battery_autodetect(present, server, expect):
    assert battery.resolve("auto", smbus_factory=FakeBus(present), server_present=lambda: server) == expect


def test_battery_explicit_setting_skips_probe():
    boom = lambda: (_ for _ in ()).throw(AssertionError("probed"))  # noqa: E731
    assert battery.resolve("upslite", server_present=boom) == "upslite"
    assert battery.resolve("none", server_present=boom) == "none"


def test_upslite_reader():
    bus = FakeBus({0x36}, {0x02: [0xD0, 0x00], 0x04: [0x4E, 0x40]})
    u = UpsLite(smbus_factory=bus, gpio_factory=lambda pin: FakePin(1))
    b = run(u.refresh())
    assert (b.percent, b.charging, b.plugged, u.voltage) == (78, True, True, 4.16)
    assert u.available and not u.has_rtc and not u.has_buttons
    u.quick_start()
    assert bus.writes == [(0x36, 0x06, [0x40, 0x00])]


def test_upslite_without_charge_pin_or_gauge():
    def no_gpio(pin):
        raise RuntimeError("no gpio")
    u = UpsLite(smbus_factory=FakeBus({0x36}, {0x02: [0xC8, 0], 0x04: [50, 0]}), gpio_factory=no_gpio)
    assert u.read().percent == 50 and u.read().charging is False
    gone = UpsLite(smbus_factory=FakeBus(()), gpio_factory=no_gpio)
    assert gone.read().percent is None and not gone.available


def test_battery_make():
    cfg = Config()
    assert isinstance(battery.make("pisugar", cfg), PiSugar)
    assert isinstance(battery.make("upslite", cfg), UpsLite)
    assert battery.make("none", cfg) is None


# ------------------------------------------------------------------ e-ink model

def test_epd_model_normalize_and_persist(tmp_path):
    assert [normalize_model(x) for x in ("v2", "3", "epd2in13_V4", "V5", None)] == ["V2", "V3", "V4", None, None]
    f = str(tmp_path / "epd-model")
    assert resolve_epd_model("auto", f) == "V4"          # nothing picked yet
    assert save_model("3", f) == "V3"
    assert load_saved_model(f) == "V3"
    assert resolve_epd_model("auto", f) == "V3"          # the selftest's pick
    assert resolve_epd_model("V2", f) == "V2"            # explicit config wins
    assert resolve_epd_model("bogus", f) == "V3"
    with pytest.raises(ValueError):
        save_model("V9", f)


def _fake_driver(two_phase):
    calls = []

    class EPD:
        width, height = 122, 250
        FULL_UPDATE, PART_UPDATE = 0, 1

        if two_phase:
            def init(self, update):
                calls.append(("init", update))
        else:
            def init(self):
                calls.append(("init",))

        def getbuffer(self, image):
            assert image.size == (122, 250)
            return b"buf"

        def displayPartBaseImage(self, buf):
            calls.append("base")

        def displayPartial(self, buf):
            calls.append("partial")

        def display(self, buf):
            calls.append("display")

        def sleep(self):
            calls.append("sleep")

    return types.SimpleNamespace(EPD=EPD), calls


def test_v2_partial_needs_part_update_init_once():
    mod, calls = _fake_driver(two_phase=True)
    img = pattern("V2")
    d = EpdDisplay("V2", module=mod)
    d.show(img, urgent=True, now=0.0)                        # first push is always full
    d.show(pattern("V3"), urgent=True, now=1.0)
    d.show(pattern("V4"), urgent=True, now=2.0)
    assert calls == [("init", 0), ("init", 0), "base", ("init", 1), "partial", "partial"]
    d.show(img, now=500.0)                                   # 3-minute full refresh: back to FULL_UPDATE
    assert calls[-2:] == [("init", 0), "base"]
    d.show(pattern("V3"), urgent=True, now=501.0)
    assert calls[-2:] == [("init", 1), "partial"]


@pytest.mark.parametrize("model", ["V3", "V4"])
def test_v3_v4_partial_without_extra_init(model):
    mod, calls = _fake_driver(two_phase=False)
    d = EpdDisplay(model, module=mod)
    d.show(pattern("V2"), urgent=True, now=0.0)
    d.show(pattern("V3"), urgent=True, now=1.0)
    assert calls == [("init",), ("init",), "base", "partial"]
    d.final(pattern("V4"))
    assert calls[-3:] == [("init",), "base", "sleep"]


def test_panel_plain_for_selftest():
    mod, calls = _fake_driver(two_phase=True)
    p = EpdPanel("V2", mod)
    p.plain(pattern("V2"))
    assert calls == [("init", 0), "display"]


def test_test_pattern_differs_per_model():
    imgs = {m: pattern(m).tobytes() for m in ("V2", "V3", "V4")}
    assert len(set(imgs.values())) == 3
    assert pattern("V2").size == (122, 250)


# ------------------------------------------------------------------ lite app

async def make_lite(tmp_path):
    cfg = Config(data_dir=str(tmp_path), png_dir=str(tmp_path / "png"))
    world, deps = build_sim(cfg, 1.0, "lite")
    app = App(cfg, simulate=False, profile="lite", model_slug="pi-zero-w", **deps)
    app.sessions.start("boot")
    return app, world, deps


def test_lite_build_has_no_gps_compass_battery_or_6e(tmp_path):
    app, _world, deps = run(make_lite(tmp_path))
    assert [s.iface for s in deps["wifi_scanners"]] == ["wlan0"]
    assert deps["gps_client"] is None and not deps["compass"].present and deps["pisugar"] is None
    assert app.rtc is None
    assert app.pages.page == "trip"   # first boot on a lite build


def test_lite_hello_bands_and_model(tmp_path):
    app, _w, deps = run(make_lite(tmp_path))
    for s in deps["wifi_scanners"]:
        s.ok = True
    h = app.hello()
    assert h["bands"] == ["2.4", "ble"]
    assert h["model"] == "pi-zero-w" and h["gps"] is False and h["compass"] is False
    st = app.status_event()
    assert st["gps"]["fix"] == 0 and st["gps"]["lat"] is None and st["adapter"] is False
    assert st["bat"] is None


def test_full_hello_unchanged(tmp_path):
    async def go():
        cfg = Config(data_dir=str(tmp_path), png_dir=str(tmp_path / "png"))
        _w, deps = build_sim(cfg, 1.0)
        return App(cfg, simulate=True, **deps)
    app = run(go())
    assert app.hello()["bands"] == ["2.4", "5", "6", "ble"]
    assert app.hello()["model"] == "pi-zero-2w"


def test_lite_rows_have_null_fix_and_no_csv(tmp_path):
    from warwalker_scanner.ble import BleDevice
    from warwalker_scanner.wifi import WifiBss
    app, _w, _d = run(make_lite(tmp_path))
    app.on_wifi("wlan0", [WifiBss("aa:bb:cc:00:00:01", "Cafe", 2437, 6, -60, "[ESS]")])
    app.on_ble(BleDevice("11:22:33:44:55:66", "tag", -70, 76))
    rows = [e for e in app.link.sent if e["t"] in ("wifi", "ble")]
    assert len(rows) == 2
    for e in rows:
        assert e["lat"] is None and e["lon"] is None and e["alt"] is None and e["acc"] is None
    assert app.sessions.current.rows == 0       # the Pi CSV only takes rows with a fix


def test_phone_position_from_optional_stats(tmp_path):
    app, _w, _d = run(make_lite(tmp_path))
    assert app.display_position() is None
    cmd = protocol.validate_command({"cmd": "stats", "dist": 10, "lat": 30.27, "lon": -97.74, "acc": 6})
    app.handle_command(cmd)
    assert app.display_position() == (30.27, -97.74)
    m = app.model()
    assert m.lite and m.phone_pos == (30.27, -97.74) and m.phone_acc == 6.0 and not m.battery_shown
    # rows still go out with a null fix: the phone geotags them by time
    from warwalker_scanner.wifi import WifiBss
    app.on_wifi("wlan0", [WifiBss("aa:bb:cc:00:00:02", "X", 2412, 1, -50, "[ESS]")])
    assert app.link.sent[-1]["lat"] is None
    assert app.recent_nets and app.recent_nets[-1][1] == (30.27, -97.74)
    # stale after the TTL; junk ignored
    app.phone_stats_at -= 60
    assert app.display_position() is None
    app.handle_command({"cmd": "stats", "lat": 200.0, "lon": 0.0})
    assert app.display_position() is None


def test_stats_without_position_still_valid():
    cmd = protocol.validate_command({"cmd": "stats", "dist": 3410, "moving": 1457})
    assert "lat" not in cmd


def test_upslite_app_has_battery_but_no_rtc_or_button_task(tmp_path):
    async def go():
        cfg = Config(data_dir=str(tmp_path), png_dir=str(tmp_path / "png"))
        _w, deps = build_sim(cfg, 1.0, "lite")
        ups = UpsLite(smbus_factory=FakeBus({0x36}, {0x02: [0xD0, 0], 0x04: [61, 0]}),
                      gpio_factory=lambda p: FakePin(0))
        ups.read()
        deps["pisugar"] = ups
        return App(cfg, profile="lite", **deps)
    app = run(go())
    assert app.rtc is None
    m = app.model()
    assert m.battery_shown and m.battery == 61 and not m.charging


def test_lite_simulate_end_to_end(tmp_path):
    async def go():
        cfg = Config(data_dir=str(tmp_path), png_dir=str(tmp_path / "png"))
        world, deps = build_sim(cfg, 6.0, "lite")
        app = App(cfg, simulate=True, profile="lite", **deps)
        await app.run(duration=4.0, extra=[fake_phone(app, world, send_position=True)])
        return app
    app = run(go())
    rows = [e for e in app.link.sent if e["t"] in ("wifi", "ble")]
    assert rows and all(e["lat"] is None for e in rows)
    assert {e.get("freq", 2412) < 3000 for e in rows if e["t"] == "wifi"} == {True}
    assert os.path.exists(os.path.join(str(tmp_path), "png", "latest.png"))


# ------------------------------------------------------------------ pages without GPS

def _lite_models():
    plain = ScreenModel(clock="09:10", lite=True, battery_shown=False)
    phone = ScreenModel(clock="09:10", lite=True, battery=55, phone_pos=(30.2672, -97.7431), phone_acc=6.0)
    phone.last_pos = phone.phone_pos
    phone.track = [(30.2670, -97.7431), (30.2672, -97.7431)]
    phone.recent_nets = [((30.26721, -97.74312), True)]
    phone.counts = {"2.4": 30, "5": 0, "6": 0, "ble": 12}
    return {"plain": plain, "phone": phone}


@pytest.mark.parametrize("page", PAGES)
@pytest.mark.parametrize("variant", ["plain", "phone"])
def test_lite_pages_render(page, variant):
    m = _lite_models()[variant]
    im = render(m, page)
    assert im.size == (W, H) and im.mode == "1"
    assert im.convert("L").histogram()[0] > 400


def test_header_hides_battery_without_backend():
    with_bat = ScreenModel(clock="09:10", battery=80)
    without = ScreenModel(clock="09:10", battery=None, battery_shown=False)
    a = render(with_bat, "compass").crop((W - 40, 0, W, 12))
    b = render(without, "compass").crop((W - 40, 0, W, 12))
    assert a.tobytes() != b.tobytes()
    # the battery is white on the black header bar: hiding it leaves fewer white pixels
    assert b.convert("L").histogram()[255] < a.convert("L").histogram()[255]


def test_lite_sats_page_has_no_6e_chip():
    full = render(ScreenModel(adapter_ok=False), "sats").crop((0, 222, W, 250))
    lite = render(ScreenModel(adapter_ok=False, lite=True), "sats").crop((0, 222, W, 250))
    assert full.tobytes() != lite.tobytes()
