"""Bluetooth controller choice from fake sysfs trees (Pi Zero 2 W + MT7921AU combo stick)."""

import asyncio
import json
import os

from warwalker_scanner import btadapter
from warwalker_scanner.btadapter import choose, list_controllers, resolve
from warwalker_scanner.config import Config

UART_DEV = "devices/platform/soc/3f201000.serial/serial0/serial0-0"
SDIO_DEV = "devices/platform/soc/3f300000.mmcnr/mmc_host/mmc1/mmc1:0001/mmc1:0001:2"
USB_DEV = "devices/platform/soc/3f980000.usb/usb1/1-1/1-1:1.3"


def add_hci(sysfs, name, dev, bus):
    """Lay out an hciN like the kernel does: the class link points at
    <device>/bluetooth/hciN, `device` points back at <device>, whose
    `subsystem` links to /sys/bus/<bus>."""
    devdir = os.path.join(sysfs, dev)
    hci = os.path.join(devdir, "bluetooth", name)
    os.makedirs(hci, exist_ok=True)
    os.makedirs(os.path.join(sysfs, "bus", bus), exist_ok=True)
    sub = os.path.join(devdir, "subsystem")
    if not os.path.islink(sub):
        os.symlink(os.path.join(sysfs, "bus", bus), sub)
    os.symlink(devdir, os.path.join(hci, "device"))
    cls = os.path.join(sysfs, "class", "bluetooth")
    os.makedirs(cls, exist_ok=True)
    os.symlink(hci, os.path.join(cls, name))


def test_stick_registered_first_still_picks_onboard(tmp_path):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci0", USB_DEV, "usb")
    add_hci(sysfs, "hci1", UART_DEV, "serial")
    ctrls = list_controllers(sysfs)
    assert [(c.name, c.bus, c.usb) for c in ctrls] == [("hci0", "usb", True), ("hci1", "serial", False)]
    assert choose("auto", ctrls)[0] == "hci1"
    assert choose(None, ctrls)[0] == "hci1"
    assert choose("", ctrls)[0] == "hci1"


def test_onboard_only_and_sdio(tmp_path):
    add_hci(str(tmp_path / "a"), "hci0", UART_DEV, "serial")
    assert choose("auto", list_controllers(str(tmp_path / "a")))[0] == "hci0"
    add_hci(str(tmp_path / "b"), "hci0", USB_DEV, "usb")
    add_hci(str(tmp_path / "b"), "hci1", SDIO_DEV, "sdio")
    name, why = choose("auto", list_controllers(str(tmp_path / "b")))
    assert name == "hci1" and "SDIO" in why


def test_numeric_order_not_lexical(tmp_path):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci10", UART_DEV, "serial")
    add_hci(sysfs, "hci2", UART_DEV.replace("serial0-0", "serial0-1"), "serial")
    assert [c.name for c in list_controllers(sysfs)] == ["hci2", "hci10"]
    assert choose("auto", list_controllers(sysfs))[0] == "hci2"


def test_usb_path_without_subsystem_link_counts_as_usb(tmp_path):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci0", USB_DEV, "usb")
    os.unlink(os.path.join(sysfs, USB_DEV, "subsystem"))
    (c,) = list_controllers(sysfs)
    assert c.bus == "unknown" and c.usb


def test_explicit_config_wins(tmp_path):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci0", USB_DEV, "usb")
    add_hci(sysfs, "hci1", UART_DEV, "serial")
    assert choose("hci0", list_controllers(sysfs)) == ("hci0", "bt_adapter=hci0 from the config")
    name, why = choose("hci3", list_controllers(sysfs))
    assert name == "hci3" and "not present" in why


def test_only_usb_waits_then_falls_back(tmp_path):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci0", USB_DEV, "usb")
    ctrls = list_controllers(sysfs)
    assert choose("auto", ctrls, allow_usb=False)[0] is None
    assert choose("auto", ctrls, allow_usb=True)[0] == "hci0"


def test_nothing_found_assumes_hci0(tmp_path):
    assert list_controllers(str(tmp_path)) == []
    assert choose("auto", [])[0] == "hci0"


def test_connection_entries_ignored(tmp_path):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci0", UART_DEV, "serial")
    os.makedirs(os.path.join(sysfs, "class", "bluetooth", "hci0:64"))
    assert [c.name for c in list_controllers(sysfs)] == ["hci0"]


def test_resolve_waits_for_onboard_then_uses_it(tmp_path):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci0", USB_DEV, "usb")

    async def go():
        async def late_onboard():
            await asyncio.sleep(0.05)
            add_hci(sysfs, "hci1", UART_DEV, "serial")
        t = asyncio.ensure_future(late_onboard())
        name = await resolve("auto", sysfs, wait=5.0, poll=0.01)
        await t
        return name
    assert asyncio.run(go()) == "hci1"


def test_resolve_falls_back_after_wait(tmp_path, caplog):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci0", USB_DEV, "usb")
    caplog.set_level("INFO")
    assert asyncio.run(resolve("auto", sysfs, wait=0.03, poll=0.01)) == "hci0"
    assert "Bluetooth controller hci0" in caplog.text and "USB" in caplog.text


def test_cli_prints_found_and_chosen(tmp_path, capsys, monkeypatch):
    sysfs = str(tmp_path)
    add_hci(sysfs, "hci0", USB_DEV, "usb")
    add_hci(sysfs, "hci1", UART_DEV, "serial")
    real = btadapter.list_controllers
    monkeypatch.setattr(btadapter, "list_controllers", lambda: real(sysfs))
    assert btadapter.main(["auto"]) == 0
    out = capsys.readouterr().out.splitlines()
    assert out[0].startswith("found hci0 (USB)")
    assert out[1].startswith("found hci1 (onboard UART)")
    assert out[2].startswith("chosen hci1 ")


def test_config_default_and_old_key(tmp_path):
    assert Config().bt_adapter == "auto"
    p = tmp_path / "scanner.json"
    p.write_text(json.dumps({"ble_adapter": "hci1"}))
    assert Config.load(str(p)).bt_adapter == "hci1"
    p.write_text(json.dumps({"ble_adapter": "hci1", "bt_adapter": "hci2"}))
    assert Config.load(str(p)).bt_adapter == "hci2"
