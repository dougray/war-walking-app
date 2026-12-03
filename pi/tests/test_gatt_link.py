import asyncio
import json
import os

from warwalker_scanner.gatt import GattLink
from warwalker_scanner.protocol import Reassembler, encode


def make():
    got = []
    link = GattLink(got.append, lambda: {"t": "hello", "seq": 0, "proto": 1})
    return link, got


def drain(link):
    out = []
    while True:
        c = link.next_chunk()
        if c is None:
            return out
        out.append(c)


def test_nothing_sent_until_subscribed_then_hello_first():
    link, _ = make()
    assert not link.send({"t": "status"})
    link.on_subscribe()
    link.send({"t": "status", "seq": 1})
    chunks = drain(link)
    assert all(len(c) <= 20 for c in chunks)
    r = Reassembler()
    msgs = [m for c in chunks for m in r.feed(c)]
    assert [m["t"] for m in msgs] == ["hello", "status"]


def test_mtu_from_write_options_grows_chunks():
    link, got = make()
    link.on_subscribe()
    drain(link)
    link.set_mtu(185)
    link.send({"t": "wifi", "seq": 1, "ssid": "x" * 400})
    chunks = drain(link)
    assert max(len(c) for c in chunks) == 182


def test_commands_written_in_pieces():
    link, got = make()
    data = encode({"cmd": "replay", "from": 7}) + encode({"cmd": "bogus"}) + encode({"cmd": "stop"})
    for i in range(0, len(data), 5):
        link.on_write(data[i:i + 5])
    assert got == [{"cmd": "replay", "from": 7}, {"cmd": "stop"}]
    assert link.bad_commands == 1


def test_info_value_is_hello():
    link, _ = make()
    assert json.loads(link.info_value()) == {"t": "hello", "seq": 0, "proto": 1}


def test_queue_cap_drops_only_status():
    link, _ = make()
    link.on_subscribe()
    for i in range(10):
        link.send({"t": "status", "seq": i})
    for i in range(link.MAX_QUEUED_MSGS):
        link.send({"t": "wifi", "seq": 100 + i})  # no event log attached: kept anyway
    assert link.dropped == 10  # the statuses made room, no wifi event dropped
    r = Reassembler()
    got = [m for c in drain(link) for m in r.feed(c)]
    assert [m["seq"] for m in got if m["t"] == "wifi"] == list(range(100, 100 + link.MAX_QUEUED_MSGS))


def test_pump_delivers_through_notify():
    async def go():
        link, _ = make()
        sent = []
        task = asyncio.ensure_future(link.pump(sent.append, pace=0))
        link.on_subscribe()
        link.send({"t": "mark", "seq": 1})
        await asyncio.sleep(0.05)
        task.cancel()
        r = Reassembler()
        return [m for c in sent for m in r.feed(c)]
    msgs = asyncio.run(go())
    assert [m["t"] for m in msgs] == ["hello", "mark"]


def test_bluez_dbus_interfaces_build():
    """The D-Bus classes are only exercised on the Pi, but their signatures are
    validated by dbus-next at class creation, so build them here when available."""
    import pytest
    pytest.importorskip("dbus_next")
    from warwalker_scanner.gatt import _bluez_classes, _mtu_from
    from warwalker_scanner import protocol
    Service, Characteristic, Advertisement, UuidOnly = _bluez_classes()
    UuidOnly("WarWalker-ABCD")
    link, got = make()
    events = Characteristic(protocol.EVENTS_UUID, "/org/warwalker/app/service0", ["notify"], link, "events")
    cmds = Characteristic(protocol.COMMANDS_UUID, "/org/warwalker/app/service0",
                          ["write", "write-without-response"], link, "commands")
    info = Characteristic(protocol.INFO_UUID, "/org/warwalker/app/service0", ["read"], link, "info")
    Service(protocol.SERVICE_UUID)
    Advertisement("WarWalker-ABCD")
    from dbus_next import Variant
    # call the handlers the way BlueZ would (the decorator keeps the plain function)
    cmds.WriteValue.__wrapped__(cmds, encode({"cmd": "stop"}), {"mtu": Variant("q", 185)})
    assert got == [{"cmd": "stop"}] and link.mtu == 185
    whole = info.ReadValue.__wrapped__(info, {})
    assert json.loads(whole)["t"] == "hello"
    assert info.ReadValue.__wrapped__(info, {"offset": Variant("q", 5)}) == whole[5:]
    events.StartNotify.__wrapped__(events)
    assert link.subscribed
    events.StopNotify.__wrapped__(events)
    assert not link.subscribed


# ----------------------------------------------------------- lazy replay (finding 3)

def _session(tmp_path, n):
    from warwalker_scanner.session import Fix, SessionManager
    m = SessionManager(str(tmp_path))
    _, s = m.start("run")
    fix = Fix(30.27, -97.74, 150.0, 5.0)
    for i in range(n):
        s.observe_wifi("02:00:00:%02x:%02x:%02x" % (i >> 16, (i >> 8) & 255, i & 255), "n%d" % i,
                       "[ESS]", 2412, 1, -60, "2.4", fix)
    return m, s


def _drain_msgs(link):
    r = Reassembler()
    out = []
    while True:
        c = link.next_chunk()
        if c is None:
            return out
        out.extend(r.feed(c))


def test_replay_5000_events_paged_in_order_nothing_dropped(tmp_path):
    m, s = _session(tmp_path, 5000)
    link, _ = make()
    link.current_log = lambda: s.events
    link.on_subscribe()
    link.replay(s.events, 0, s.seq)
    # live events arriving while the replay is pending queue up behind it
    from warwalker_scanner.session import Fix
    for i in range(3):
        link.send(s.observe_wifi("0a:00:00:00:00:%02x" % i, "late", "[ESS]", 2437, 6, -50, "2.4",
                                 Fix(30.3, -97.7)))
    link.send({"t": "status", "seq": s.next_seq()})
    msgs = _drain_msgs(link)
    seqs = [x["seq"] for x in msgs if x["t"] == "wifi"]
    assert seqs == list(range(1, 5004))
    assert link.dropped == 0
    assert link.max_queued <= link.REPLAY_PAGE + link.REFILL_BELOW + 5  # never near the 2,000 cap
    assert link.max_queued < link.MAX_QUEUED_MSGS
    assert not link.replay_pending()


def test_status_waits_behind_a_paged_replay(tmp_path):
    """NOTES.md: the phone counts a replay as settled after 3 statuses, so no
    status may overtake replayed events still in the log."""
    m, s = _session(tmp_path, 1000)
    link, _ = make()
    link.current_log = lambda: s.events
    link.on_subscribe()
    _drain_msgs(link)  # hello
    link.replay(s.events, 0, s.seq)
    r = Reassembler()
    out = []
    statuses = 0
    while True:
        c = link.next_chunk()
        if c is None:
            break
        out.extend(r.feed(c))
        if len(out) % 50 == 0 and statuses < 5:   # statuses keep arriving while it pages
            statuses += 1
            link.send({"t": "status", "seq": s.next_seq()})
    types = [x["t"] for x in out]
    first_status = types.index("status")
    assert all(t == "wifi" for t in types[:first_status]) and types.count("wifi") == 1000
    assert first_status == 1000 and types.count("status") == 1  # only the newest held one


def test_replay_from_skips_what_the_phone_has(tmp_path):
    m, s = _session(tmp_path, 300)
    link, _ = make()
    link.current_log = lambda: s.events
    link.on_subscribe()
    link.replay(s.events, 250, s.seq)
    seqs = [x["seq"] for x in _drain_msgs(link) if x["t"] == "wifi"]
    assert seqs == list(range(251, 301))


def test_overflow_defers_logged_events_to_the_log(tmp_path):
    """A phone that drains slower than we scan: live logged events past the cap
    are sent later from the event log, in order; only status is ever dropped."""
    m, s = _session(tmp_path, 0)
    link, _ = make()
    link.current_log = lambda: s.events
    link.on_subscribe()
    from warwalker_scanner.session import Fix
    sent_seqs = []
    for i in range(link.MAX_QUEUED_MSGS + 500):
        ev = s.observe_wifi("0b:00:00:00:%02x:%02x" % (i >> 8, i & 255), "x", "[ESS]", 2412, 1, -70, "2.4",
                            Fix(30.27, -97.74))
        sent_seqs.append(ev["seq"])
        link.send(ev)
        if i % 100 == 0:
            link.send({"t": "status", "seq": s.next_seq()})
    assert link.deferred > 0
    seqs = [x["seq"] for x in _drain_msgs(link) if x["t"] == "wifi"]
    assert seqs == sent_seqs


def test_ended_after_rollover_comes_from_the_old_log(tmp_path):
    m, s = _session(tmp_path, 10)
    link, _ = make()
    link.current_log = lambda: m.current.events if m.current else None
    link.on_subscribe()
    link.replay(s.events, 0, s.seq)          # pending: forces the ended event through a range
    ended, s2 = m.start("next")
    link.send(ended, log_=m.last_ended.events)
    msgs = _drain_msgs(link)
    assert [x["t"] for x in msgs][-1] == "ended" and msgs[-1]["session"] == "run"


# ----------------------------------------------------------- BlueZ server (findings 2, 6)

def _fake_msg(iface, member, body, path="/"):
    from types import SimpleNamespace
    return SimpleNamespace(interface=iface, member=member, body=body, path=path)


def test_bluez_restart_and_adapter_loss_trigger_reregistration():
    async def go():
        from warwalker_scanner.gatt import BluezGattServer
        link, _ = make()
        srv = BluezGattServer(link)
        srv._need = asyncio.Event()
        srv.registered = True
        link.on_subscribe()
        srv.on_signal(_fake_msg("org.freedesktop.DBus", "NameOwnerChanged", ["org.bluez", ":1.4", ""]))
        assert not srv.registered and not link.subscribed and srv._need.is_set()
        srv._need.clear()
        srv.on_signal(_fake_msg("org.freedesktop.DBus", "NameOwnerChanged", ["org.bluez", "", ":1.9"]))
        assert srv._need.is_set()
        srv._need.clear()
        srv.on_signal(_fake_msg("org.freedesktop.DBus.ObjectManager", "InterfacesAdded",
                                ["/org/bluez/hci0", {"org.bluez.Adapter1": {}}]))
        assert srv._need.is_set()
        srv._need.clear()
        srv.registered = True
        srv.on_signal(_fake_msg("org.freedesktop.DBus.ObjectManager", "InterfacesRemoved",
                                ["/org/bluez/hci0", ["org.bluez.Adapter1"]]))
        assert not srv.registered and srv._need.is_set()
        # unrelated signals are ignored and never consumed
        srv._need.clear()
        assert srv.on_signal(_fake_msg("org.freedesktop.DBus", "NameOwnerChanged", ["org.foo", "", ":1"])) is False
        assert not srv._need.is_set()
    asyncio.run(go())


def test_device_disconnect_resets_subscription_and_readvertises():
    async def go():
        from warwalker_scanner.gatt import BluezGattServer
        link, _ = make()
        srv = BluezGattServer(link)
        srv._need = asyncio.Event()
        srv.registered = True
        calls = []

        async def fake_call(path, iface, member, sig="", body=None, destination="org.bluez"):
            calls.append(member)
            if member == "GetManagedObjects":
                return [{"/org/bluez/hci0/dev_AA": {"org.bluez.Device1": {"Connected": False}}}]
            return []

        async def fake_adv():
            calls.append("register_adv")
            return "uuid"
        srv._call = fake_call
        srv._register_adv = fake_adv
        link.on_subscribe()
        srv.on_signal(_fake_msg("org.freedesktop.DBus.Properties", "PropertiesChanged",
                                ["org.bluez.Device1", {"Connected": False}, []], path="/org/bluez/hci0/dev_AA"))
        await asyncio.sleep(0.05)
        assert not link.subscribed
        assert "UnregisterAdvertisement" in calls and "register_adv" in calls
    asyncio.run(go())


def test_advertisement_falls_back_to_uuid_only():
    import pytest
    pytest.importorskip("dbus_next")

    async def go():
        from warwalker_scanner.gatt import BluezGattServer
        link, _ = make()
        srv = BluezGattServer(link)

        class Bus:
            def __init__(self):
                self.exported = {}

            def export(self, path, obj):
                self.exported[path] = obj

            def unexport(self, path):
                self.exported.pop(path, None)
        srv._bus = Bus()
        tried = []

        async def fake_call(path, iface, member, sig="", body=None, destination="org.bluez"):
            tried.append(type(srv._bus.exported["/org/warwalker/adv0"]).__name__)
            if len(tried) == 1:
                raise RuntimeError("org.bluez.Error.Failed Advertising data too long")
            return []
        srv._call = fake_call
        return await srv._register_adv(), tried
    variant, tried = asyncio.run(go())
    assert variant == "uuid" and tried == ["Advertisement", "UuidOnlyAdvertisement"]


def test_object_manager_answers_at_the_application_root(tmp_path):
    """BlueZ calls GetManagedObjects on APP_PATH. dbus-next answers it for any
    path with the objects below it, so no explicit ObjectManager is needed."""
    import pytest
    pytest.importorskip("dbus_next")
    import socket
    from dbus_next import Message
    from dbus_next.aio import MessageBus
    from warwalker_scanner.gatt import APP_PATH, BluezGattServer
    sock_path = "/tmp/ww-om-%d.sock" % os.getpid()  # AF_UNIX paths must be short
    srv_sock = socket.socket(socket.AF_UNIX)
    try:
        if os.path.exists(sock_path):
            os.unlink(sock_path)
        srv_sock.bind(sock_path)
        srv_sock.listen(1)

        async def go():
            bus = MessageBus(bus_address="unix:path=" + sock_path)  # never authenticates
            link, _ = make()
            srv = BluezGattServer(link)
            srv._bus = bus
            srv._export_gatt()
            m = Message(path=APP_PATH, interface="org.freedesktop.DBus.ObjectManager",
                        member="GetManagedObjects", serial=1, sender=":1.1")
            out = []
            bus._find_message_handler(m)(m, out.append)
            await asyncio.sleep(0.05)
            return out[0]
        reply = asyncio.run(go())
    finally:
        srv_sock.close()
        if os.path.exists(sock_path):
            os.unlink(sock_path)
    objs = reply.body[0]
    assert set(objs) == {APP_PATH + "/service0"} | {APP_PATH + "/service0/char%d" % i for i in range(3)}
    assert "org.bluez.GattService1" in objs[APP_PATH + "/service0"]
