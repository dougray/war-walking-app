"""Entry point: `python -m warwalker_scanner [--simulate] ...`"""

import argparse
import asyncio
import logging
import os
import sys

from .app import App
from .compass import Compass, detect
from .config import Config
from .display import make_display
from .gps import GpsdClient, GpsState
from .hardware import apply_low_power, apply_profile
from .wifi import WifiScanner


def build_real(cfg: Config, bt_adapter: str, profile: str = "full", battery_backend: str = "pisugar"):
    """Real hardware. `profile` and `battery_backend` are already resolved
    (hardware.resolve_profile / battery.resolve); cfg already has the profile applied."""
    from . import battery
    from .ble import BleScanner
    from .buttons import GpioButtons
    from .display import resolve_epd_model
    from .gatt import BluezGattServer, GattLink

    state = GpsState()
    lite = profile == "lite"

    def link_factory(on_command, hello):
        link = GattLink(on_command, hello)
        link.server = BluezGattServer(link, bt_adapter)
        return link

    scanners = [WifiScanner(iface, interval=cfg.scan_interval,
                            bands=set(bands) if bands else None,
                            runner=_runner(cfg.passive_scan))
                for iface, bands in cfg.wifi_ifaces.items()]
    return dict(
        wifi_scanners=scanners,
        ble_scanner=BleScanner(bt_adapter),  # same controller as GATT
        gps_state=state,
        # lite: no GPS module and no compass; rows go out with a null fix, the phone geotags them
        gps_client=None if lite else GpsdClient(state, cfg.gpsd_host, cfg.gpsd_port),
        compass=Compass(None if lite else detect(cfg.i2c_bus), os.path.join(cfg.data_dir, "compass-cal.json"),
                        cfg.compass_declination, cfg.compass_mount_offset),
        pisugar=battery.make(battery_backend, cfg),
        display=make_display(cfg.display, cfg.png_dir, cfg.partial_every, cfg.full_every,
                             resolve_epd_model(cfg.epd_model, cfg.epd_model_file)),
        buttons=GpioButtons(cfg.button_prev_pin, cfg.button_next_pin),
        link_factory=link_factory if cfg.gatt else None,
    )


def _runner(passive: bool):
    from .wifi import run_iw_scan

    async def run(iface: str) -> str:
        return await run_iw_scan(iface, passive=passive)
    return run


def build_sim(cfg: Config, speedup: float, profile: str = "full"):
    """Fakes for --simulate. profile="lite" fakes a reflashed pwnagotchi: onboard
    wlan0 only, no GPS, no compass, no battery; the fake phone sends its position."""
    from .buttons import FakeButtons
    from .sim import (FakeBleScanner, FakeGps, FakeIwRunner, FakeMagnetometer, FakePiSugar,
                      LoopbackLink, SimWorld)

    lite = profile == "lite"
    if lite:
        apply_profile(cfg, "lite")
    world = SimWorld(speedup=speedup)
    state = GpsState()
    runner = FakeIwRunner(world, {k: v for k, v in cfg.wifi_ifaces.items()})
    scanners = [WifiScanner(iface, runner=runner, interval=cfg.scan_interval,
                            bands=set(bands) if bands else None, present=lambda _i: True)
                for iface, bands in cfg.wifi_ifaces.items()]
    compass = Compass(FakeMagnetometer(world), os.path.join(cfg.data_dir, "compass-cal.json"),
                      declination=0.0)
    compass.cal.valid = True  # the fake field needs no calibration
    if lite:
        compass = Compass(None, os.path.join(cfg.data_dir, "compass-cal.json"), declination=0.0)
    # press "next" through all four pages, then back to the compass
    buttons = FakeButtons([(3, "next"), (6, "next"), (9, "next"), (12, "next"), (13, "tap")])
    return world, dict(
        wifi_scanners=scanners,
        ble_scanner=FakeBleScanner(world),
        gps_state=state,
        gps_client=None if lite else FakeGps(world, state),
        compass=compass,
        pisugar=None if lite else FakePiSugar(),
        display=make_display("png", cfg.png_dir, 1.0, cfg.full_every),
        buttons=buttons,
        link_factory=lambda on_cmd, hello: LoopbackLink(on_cmd, hello),
    )


async def fake_phone(app: App, world, send_position: bool = False) -> None:
    """In simulate mode, act like a connected phone: route, streets, settings, stats every 5 s."""
    link = app.link
    await asyncio.sleep(1.0)
    link.phone_command({"cmd": "time", "ts": 0})
    link.phone_command(world.route_command())
    link.phone_command(world.streets_command())
    start_new = 0
    while True:
        s = app.sessions.current
        dist = s.dist_m if s else 0.0
        stats = {"cmd": "stats", "dist": dist, "moving": app.moving_s,
                 "pace": (app.moving_s / (dist / 1000.0)) if dist > 50 else None,
                 "hr": 148 + (start_new % 9), "fresh": 0.64, "newNets": (s.rows // 9) if s else 0}
        if send_position:  # optional stats extension (pi/README.md, "Phone link extensions")
            (lat, lon), _course = world.position()
            stats.update({"lat": round(lat, 6), "lon": round(lon, 6), "acc": 5.0})
        link.phone_command(stats)
        start_new += 1
        await asyncio.sleep(5.0)


async def amain(args) -> int:
    cfg = Config.load(args.config)
    if args.data_dir:
        cfg.data_dir = args.data_dir
    if args.png_dir:
        cfg.png_dir = args.png_dir
    if args.simulate:
        if not args.data_dir:
            cfg.data_dir = os.path.abspath("sim-data")
        cfg.png_dir = cfg.png_dir or os.path.join(cfg.data_dir, "screens")
        profile = "lite" if args.profile == "lite" else "full"
        apply_low_power(cfg, 1 if args.low_power else None)
        world, deps = build_sim(cfg, args.speedup, profile)
        app = App(cfg, simulate=True, profile=profile, **deps)
        extra = [fake_phone(app, world, send_position=profile == "lite")] if not args.no_phone else []
        await app.run(duration=args.duration, extra=extra)
        s = app.sessions.last_summary() or {}
        sent = app.link.sent if app.link else []
        rows = [e for e in sent if e.get("t") in ("wifi", "ble")]
        print("simulate (%s): session %s, %d CSV rows, counts %s, %d events sent (%d rows, %d with null fix), "
              "bands %s, screens in %s" % (
                  profile, s.get("session"), s.get("rows", 0), s.get("counts"), len(sent), len(rows),
                  sum(1 for e in rows if e.get("lat") is None), app.hello()["bands"], cfg.png_dir))
        return 0
    if args.display:
        cfg.display = args.display
    if args.profile:
        cfg.profile = args.profile
    from . import battery
    from .btadapter import resolve
    from .hardware import model_slug, pi_model, resolve_profile
    profile = resolve_profile(cfg.profile, cfg.i2c_bus)
    apply_profile(cfg, profile)
    apply_low_power(cfg, 1 if args.low_power else None)
    backend = battery.resolve(cfg.battery, cfg.i2c_bus, server_present=lambda: battery.pisugar_server_present(
        cfg.pisugar_host, cfg.pisugar_port))
    model = pi_model()
    logging.getLogger(__name__).info("%s, profile %s, battery %s, wifi %s", model or "unknown board", profile,
                                     backend, ",".join(cfg.wifi_ifaces))
    app = App(cfg, profile=profile, model_slug=model_slug(model),
              **build_real(cfg, await resolve(cfg.bt_adapter), profile, backend))
    await app.run(duration=args.duration)
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="warwalker-scanner")
    ap.add_argument("--config", help="JSON config (default /etc/warwalker/scanner.json)")
    ap.add_argument("--simulate", action="store_true", help="fake radios/GPS/buttons; pages go to PNG")
    ap.add_argument("--data-dir", help="sessions, CSVs, settings (simulate default ./sim-data)")
    ap.add_argument("--png-dir", help="where PNG pages go (display=png / simulate)")
    ap.add_argument("--display", choices=["epd", "png", "none"], help="override the display output")
    ap.add_argument("--duration", type=float, help="exit after N seconds")
    ap.add_argument("--profile", choices=["auto", "full", "lite"],
                    help="hardware profile (default: config, else auto); simulate: full unless lite")
    ap.add_argument("--low-power", action="store_true",
                    help="force single-core pacing (e-ink every 10 s, scans every 2 s)")
    ap.add_argument("--speedup", type=float, default=6.0, help="simulate: walk N times faster")
    ap.add_argument("--no-phone", action="store_true", help="simulate: no fake phone commands")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args(argv)
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO,
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    return asyncio.run(amain(args))


if __name__ == "__main__":
    sys.exit(main())
