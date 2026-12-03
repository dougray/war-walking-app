"""App wiring with the simulate fakes: command handling, status shape, replay, buttons."""
import asyncio
import json
import os

from warwalker_scanner import protocol
from warwalker_scanner.__main__ import build_sim
from warwalker_scanner.app import App
from warwalker_scanner.config import Config
from warwalker_scanner.wifi import parse_iw_scan

from conftest import fixture_text
from test_protocol import SPEC_COMMANDS, SPEC_EVENTS


def run(coro):
    return asyncio.run(coro)


async def make_app(tmp_path):
    cfg = Config(data_dir=str(tmp_path), png_dir=str(tmp_path / "png"))
    world, deps = build_sim(cfg, 1.0)
    app = App(cfg, simulate=True, **deps)
    app.sessions.start("boot")
    deps["gps_client"].cold_start_s = 0
    deps["gps_client"].tick()
    return app


def test_all_spec_commands_handled(tmp_path):
    async def go():
        app = await make_app(tmp_path)
        for line in SPEC_COMMANDS:
            app.link.phone_command(json.loads(line))
        await asyncio.sleep(0)
        return app
    app = run(go())
    sent = app.link.sent
    # start rolled over the boot session, stop ended the phone's session
    ended = [e for e in sent if e["t"] == "ended"]
    assert [e["session"] for e in ended] == ["boot", "2026-11-06T08-15-02"]
    assert app.sessions.current is None
    assert app.route.next_turn.street == "Elm St"
    assert len(app.streets["scanned"]) == 1 and len(app.streets["fresh"]) == 1
    assert app.phone_stats["hr"] == 152
    saved = json.load(open(os.path.join(str(tmp_path), "settings.json")))
    assert saved["flip"] is False and saved["fields"][0] == "dist"


def test_status_and_hello_have_spec_shape(tmp_path):
    async def go():
        app = await make_app(tmp_path)
        return app.status_event(), app.hello()
    status, hello = run(go())
    spec = {json.loads(l)["t"]: json.loads(l) for l in SPEC_EVENTS}
    assert set(status) == set(spec["status"])
    assert set(status["gps"]) == set(spec["status"]["gps"])
    assert set(status["radios"]) == {"2.4", "5", "6", "ble"}
    # simulate mode adds the optional "sim": true (docs/protocol/NOTES.md)
    assert set(hello) == set(spec["hello"]) | {"sim"} and hello["seq"] == 0 and hello["proto"] == 1
    assert hello["sim"] is True
    assert hello["session"] == "boot"
    assert json.loads(protocol.encode(hello))["sim"] is True


def test_real_mode_hello_never_has_sim(tmp_path):
    async def go():
        cfg = Config(data_dir=str(tmp_path), png_dir=str(tmp_path / "png"))
        _world, deps = build_sim(cfg, 1.0)
        return App(cfg, simulate=False, **deps).hello()  # same fakes, not flagged as a simulation
    spec = {json.loads(l)["t"]: json.loads(l) for l in SPEC_EVENTS}
    hello = run(go())
    assert "sim" not in hello and set(hello) == set(spec["hello"])


def test_simulated_macs_are_locally_administered_unicast():
    from warwalker_scanner.sim import SimWorld
    w = SimWorld()
    macs = [ap.bssid for ap in w.aps] + [d.mac for d in w.ble]
    assert len(macs) > 400
    for m in macs:
        first = int(m.split(":")[0], 16)
        assert first & 0x02, m       # locally administered
        assert not first & 0x01, m   # unicast


def test_wifi_events_have_spec_shape_and_replay(tmp_path):
    async def go():
        app = await make_app(tmp_path)
        app.on_wifi("wlan1", parse_iw_scan(fixture_text("iw_scan_wlan1.txt")))
        from warwalker_scanner.ble import BleDevice
        app.on_ble(BleDevice("11:22:33:44:55:66", "Fitbit", -80, 224))
        app.on_button("tap")
        n = len(app.link.sent)
        app.link.phone_command({"cmd": "replay", "from": 3})
        return app, n
    app, n = run(go())
    spec = {json.loads(l)["t"]: json.loads(l) for l in SPEC_EVENTS}
    wifi = [e for e in app.link.sent[:n] if e["t"] == "wifi"]
    assert len(wifi) == 10
    assert all(set(e) == set(spec["wifi"]) for e in wifi)
    ble = [e for e in app.link.sent[:n] if e["t"] == "ble"]
    assert set(ble[0]) == set(spec["ble"])
    mark = [e for e in app.link.sent[:n] if e["t"] == "mark"]
    assert set(mark[0]) == set(spec["mark"])
    replayed = app.link.sent[n:]
    assert [e["seq"] for e in replayed] == list(range(4, 13))
    # parsed directly (no WifiScanner age filter), so the stale BSS counts too
    assert app.sessions.current.counts == {"2.4": 5, "5": 4, "6": 1, "ble": 1}


def test_disabled_band_not_logged(tmp_path):
    async def go():
        app = await make_app(tmp_path)
        app.link.phone_command({"cmd": "settings", "bands": {"2.4": True, "5": True, "6": False, "ble": True}})
        app.on_wifi("wlan1", parse_iw_scan(fixture_text("iw_scan_wlan1.txt")))
        return app
    app = run(go())
    assert app.sessions.current.counts["6"] == 0


def test_buttons_pages_menu(tmp_path):
    async def go():
        app = await make_app(tmp_path)
        start = app.pages.page
        app.on_button("next")
        p1 = app.pages.page
        app.on_button("long")
        assert app.menu_open
        app.on_button("tap")  # "Flip screen"
        return app, start, p1
    app, start, p1 = run(go())
    assert start == "compass" and p1 == "map"
    assert not app.menu_open and app.settings["flip"] is True
    m = app.model()
    assert m.flip and m.has_fix and m.counts is not None


def test_simulate_run_produces_csv_and_pngs(tmp_path):
    async def go():
        cfg = Config(data_dir=str(tmp_path), png_dir=str(tmp_path / "png"))
        world, deps = build_sim(cfg, 6.0)
        deps["gps_client"].cold_start_s = 0
        app = App(cfg, simulate=True, **deps)
        await app.run(duration=4.0)
        return app
    app = run(go())
    files = os.listdir(str(tmp_path))
    csvs = [f for f in files if f.startswith("WigleWifi_")]
    assert csvs
    lines = open(os.path.join(str(tmp_path), csvs[0])).read().splitlines()
    assert lines[0].startswith("WigleWifi-1.6") and len(lines) > 10
    pngs = os.listdir(str(tmp_path / "png"))
    assert "shutdown.png" in pngs and "latest.png" in pngs


def test_supervisor_restarts_a_crashing_task(tmp_path):
    """Finding 2: a task that raises is logged and started again, not lost until shutdown."""
    async def go():
        app = await make_app(tmp_path)
        runs = {"n": 0}

        async def flaky():
            runs["n"] += 1
            if runs["n"] < 3:
                raise RuntimeError("boom")
            await asyncio.sleep(10)
        import warwalker_scanner.app as appmod
        real_sleep = asyncio.sleep

        async def fast_sleep(t):
            await real_sleep(0)
        appmod.asyncio.sleep, saved = fast_sleep, appmod.asyncio.sleep
        try:
            t = app._task("flaky", flaky)
            for _ in range(50):
                await real_sleep(0)
            t.cancel()
        finally:
            appmod.asyncio.sleep = saved
        return app, runs
    app, runs = run(go())
    assert runs["n"] == 3 and app.restarts["flaky"] == 2


def test_streets_append_extension(tmp_path):
    async def go():
        app = await make_app(tmp_path)
        line = [[30.27, -97.73], [30.28, -97.73]]
        app.link.phone_command({"cmd": "streets", "scanned": [line], "fresh": []})
        app.link.phone_command({"cmd": "streets", "scanned": [line, line], "fresh": [line], "append": True})
        a = (len(app.streets["scanned"]), len(app.streets["fresh"]))
        app.link.phone_command({"cmd": "streets", "scanned": [line], "fresh": []})
        return a, (len(app.streets["scanned"]), len(app.streets["fresh"]))
    appended, replaced = run(go())
    assert appended == (3, 1) and replaced == (1, 0)


def test_display_pushes_off_loop_and_never_overlap():
    """Finding 5: the panel push runs in a worker thread, one at a time."""
    import threading
    import time as _time
    from PIL import Image
    from warwalker_scanner.display import Display

    class Slow(Display):
        def __init__(self):
            super().__init__(partial_every=0.0)
            self.active = 0
            self.max_active = 0
            self.threads = set()

        def _push(self, image, kind):
            self.active += 1
            self.max_active = max(self.max_active, self.active)
            self.threads.add(threading.get_ident())
            _time.sleep(0.05)
            self.active -= 1

    async def go():
        d = Slow()
        ticks = 0

        async def ticker():
            nonlocal ticks
            while True:
                await asyncio.sleep(0.005)
                ticks += 1
        t = asyncio.ensure_future(ticker())
        imgs = [Image.new("1", (122, 250), i % 2) for i in range(3)]
        for im in imgs:
            await d.show_async(im, urgent=True)
        async_threads = set(d.threads)
        # final() from the loop thread while a push is still in flight waits for it
        fut = asyncio.ensure_future(d.show_async(Image.new("1", (122, 250), 0), urgent=True))
        await asyncio.sleep(0.01)
        d.final(Image.new("1", (122, 250), 1))
        await fut
        t.cancel()
        return d, ticks, async_threads
    d, ticks, async_threads = run(go())
    assert d.max_active == 1
    assert threading.get_ident() not in async_threads  # never pushed on the event-loop thread...
    assert ticks >= 10                              # ...so the loop kept running meanwhile
