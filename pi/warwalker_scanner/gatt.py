"""Protocol v1 GATT peripheral.

`GattLink` is the transport-free half (framing, chunking to the negotiated MTU,
the outgoing queue, command reassembly) and is what the app talks to.
`BluezGattServer` exports the service on BlueZ's D-Bus API with dbus-next
(`bless` hides the ATT MTU BlueZ passes in WriteValue/ReadValue options, which
we need for chunking, so we talk to BlueZ directly).
"""

import asyncio
import collections
import logging
from typing import Any, Callable, Deque, Dict, List, Optional

from . import protocol

log = logging.getLogger(__name__)


LOGGED_TYPES = ("wifi", "ble", "mark", "ended")  # same as session.LOGGED_TYPES


class _ReplayRange:
    """Logged events after_seq < seq <= upto_seq of one session's event log,
    read lazily from the log file a page at a time."""

    __slots__ = ("log", "after", "upto", "offset")

    def __init__(self, log_, after: int, upto: int) -> None:
        self.log, self.after, self.upto, self.offset = log_, after, upto, 0


class GattLink:
    """Queue of outgoing notification chunks + incoming command reassembly.

    Ordering and back-pressure: logged events (wifi / ble / mark / ended) are
    also in the session's event log, so they never have to be dropped. A
    `replay` is not loaded into memory; it becomes a range of the log that the
    pump pages in (REPLAY_PAGE events at a time) whenever the queue is nearly
    empty. While any range is pending, new logged events extend the range
    instead of jumping the queue, so the phone always receives seqs in order.
    If the queue ever fills with live events (the phone is draining slower than
    we scan), the same trick applies: the event is deferred to a log range.
    `status` messages also wait behind pending ranges (only the newest is kept),
    because the phone takes 3 statuses after a replay to mean "replay settled".
    Only `status` snapshots are ever dropped (the next one supersedes them).
    """

    MAX_QUEUED_MSGS = 2000   # soft cap on in-memory messages
    REPLAY_PAGE = 100        # events read from the log per page (well below the cap)
    REFILL_BELOW = 20        # page in more when fewer than this many messages are queued

    def __init__(self, on_command: Callable[[Dict[str, Any]], None],
                 hello: Callable[[], Dict[str, Any]],
                 current_log: Optional[Callable[[], Any]] = None) -> None:
        self.on_command = on_command
        self.hello = hello
        # () -> the current session's EventLog (or None): where deferred events live
        self.current_log = current_log
        self.subscribed = False
        self.mtu: Optional[int] = None
        self.dropped = 0          # status messages dropped (never logged events)
        self.deferred = 0         # live logged events sent later from the log instead
        self.bad_commands = 0
        self._msgs: Deque[Dict[str, Any]] = collections.deque()
        self._chunks: Deque[bytes] = collections.deque()
        self._ranges: Deque[_ReplayRange] = collections.deque()
        self._held_status: Optional[Dict[str, Any]] = None
        self._rx = protocol.Reassembler()
        self._wake = asyncio.Event() if _has_loop() else None
        self.max_queued = 0

    @property
    def chunk_size(self) -> int:
        return protocol.chunk_size_for_mtu(self.mtu)

    def set_mtu(self, mtu: Optional[int]) -> None:
        if mtu and mtu >= 23:
            self.mtu = int(mtu)

    # -- outgoing ------------------------------------------------------------
    def send(self, msg: Dict[str, Any], log_=None) -> bool:
        """Queue one message. `log_` = the EventLog holding it, if it is a logged
        event of a session other than the current one (an `ended` after rollover)."""
        if not self.subscribed:
            return False
        logged = msg.get("t") in LOGGED_TYPES and isinstance(msg.get("seq"), int)
        if not logged:
            log_ = None
        elif log_ is None and self.current_log is not None:
            log_ = self.current_log()
        if log_ is not None and (self._ranges or len(self._msgs) >= self.MAX_QUEUED_MSGS):
            self._defer(log_, msg["seq"])
            self._kick()
            return True
        if msg.get("t") == "status" and self._ranges:
            # docs/protocol/NOTES.md: statuses queue *behind* replayed events (the
            # phone treats 3 statuses after a replay as "settled"). Keep only the
            # newest; it goes out once the pending ranges are paged in.
            if self._held_status is not None:
                self.dropped += 1
            self._held_status = msg
            return True
        if len(self._msgs) >= self.MAX_QUEUED_MSGS:
            if not self._drop_oldest_status():
                if msg.get("t") == "status":
                    self.dropped += 1
                    return False
                # no log to fall back on: keep it anyway (never drop logged events)
        self._msgs.append(msg)
        self.max_queued = max(self.max_queued, len(self._msgs))
        self._kick()
        return True

    def _drop_oldest_status(self) -> bool:
        for i, m in enumerate(self._msgs):
            if m.get("t") == "status":
                del self._msgs[i]
                self.dropped += 1
                return True
        return False

    def _defer(self, log_, seq: int) -> None:
        self.deferred += 1
        last = self._ranges[-1] if self._ranges else None
        if last is not None and last.log is log_ and seq > last.upto:
            last.upto = seq
        else:
            self._ranges.append(_ReplayRange(log_, seq - 1, seq))

    def replay(self, log_, after_seq: int, upto_seq: int) -> None:
        """Queue logged events after_seq < seq <= upto_seq from `log_` (an EventLog)."""
        if not self.subscribed or upto_seq <= after_seq:
            return
        self._ranges.append(_ReplayRange(log_, after_seq, upto_seq))
        self._kick()

    def replay_pending(self) -> bool:
        return bool(self._ranges)

    def _refill(self) -> None:
        while self._ranges and len(self._msgs) < self.REFILL_BELOW:
            r = self._ranges[0]
            evs, r.offset, done = r.log.read_page(r.offset, r.after, r.upto, self.REPLAY_PAGE)
            if evs:
                r.after = evs[-1]["seq"]
                self._msgs.extend(evs)
                self.max_queued = max(self.max_queued, len(self._msgs))
            if done or r.after >= r.upto:
                self._ranges.popleft()
            elif not evs:
                break
        if not self._ranges and self._held_status is not None:
            self._msgs.append(self._held_status)
            self._held_status = None

    def _kick(self) -> None:
        if self._wake is None and _has_loop():
            self._wake = asyncio.Event()
        if self._wake is not None:
            self._wake.set()

    def next_chunk(self) -> Optional[bytes]:
        """Next notification payload, chunked with the MTU known *now*
        (a message is chunked when it reaches the head of the queue)."""
        if not self._chunks:
            if len(self._msgs) < self.REFILL_BELOW:
                self._refill()
            if self._msgs:
                self._chunks.extend(protocol.chunk(protocol.encode(self._msgs.popleft()), self.chunk_size))
        return self._chunks.popleft() if self._chunks else None

    def pending(self) -> int:
        return len(self._msgs) + len(self._chunks) + len(self._ranges)

    async def pump(self, notify: Callable[[bytes], Any], pace: float = 0.004) -> None:
        """Forever: drain the queue through `notify` (may be sync or async)."""
        while True:
            c = self.next_chunk()
            if c is None:
                if self._wake is None:
                    self._wake = asyncio.Event()
                self._wake.clear()
                await self._wake.wait()
                continue
            if not self.subscribed:
                continue
            r = notify(c)
            if asyncio.iscoroutine(r):
                await r
            if pace:
                await asyncio.sleep(pace)

    # -- subscription ----------------------------------------------------------
    def _clear(self) -> None:
        self._msgs.clear()
        self._chunks.clear()
        self._ranges.clear()
        self._held_status = None

    def on_subscribe(self) -> None:
        self.subscribed = True
        self._clear()
        self.send(self.hello())

    def on_unsubscribe(self) -> None:
        self.subscribed = False
        self._clear()
        self._rx.reset()

    # -- incoming -----------------------------------------------------------
    def on_write(self, data: bytes) -> List[Dict[str, Any]]:
        handled = []
        for obj in self._rx.feed(bytes(data)):
            try:
                cmd = protocol.validate_command(obj)
            except protocol.ProtocolError as e:
                self.bad_commands += 1
                log.warning("bad command %r: %s", obj, e)
                continue
            handled.append(cmd)
            self.on_command(cmd)
        return handled

    def info_value(self) -> bytes:
        return protocol.encode(self.hello())


def _has_loop() -> bool:
    try:
        asyncio.get_running_loop()
        return True
    except RuntimeError:
        return False


# ---------------------------------------------------------------------- BlueZ

APP_PATH = "/org/warwalker/app"
ADV_PATH = "/org/warwalker/adv0"
BLUEZ = "org.bluez"
ADAPTER_IFACE = "org.bluez.Adapter1"
DEVICE_IFACE = "org.bluez.Device1"

# Signals that tell us BlueZ lost our registration (bluetoothd restarted, the
# adapter was reset / rfkilled) or that the phone disconnected.
MATCH_RULES = (
    "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',"
    "member='NameOwnerChanged',arg0='org.bluez'",
    "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.ObjectManager'",
    "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties',"
    "member='PropertiesChanged',arg0='org.bluez.Device1'",
)

# Advertisement variants, tried in order. Legacy advertising data is 31 bytes:
# flags (3) + the 128-bit service UUID (18) leave 10, too few for
# "WarWalker-ABCD" (16 with its header). BlueZ puts LocalName into the scan
# response when it does not fit, but some BlueZ / controller combinations
# reject the advertisement instead ("Advertising data too long"), so the
# fallback advertises the UUID alone. The phone finds the scanner by service
# UUID either way; the name is cosmetic (it also shows after connecting, from
# the adapter alias = GAP device name).
ADV_VARIANTS = ("uuid+name", "uuid")


def _bluez_classes():
    """Built lazily: dbus-next is only needed on the Pi."""
    from dbus_next.service import ServiceInterface, method, dbus_property, PropertyAccess

    class Service(ServiceInterface):
        def __init__(self, uuid: str):
            super().__init__("org.bluez.GattService1")
            self._uuid = uuid

        @dbus_property(access=PropertyAccess.READ)
        def UUID(self) -> "s":
            return self._uuid

        @dbus_property(access=PropertyAccess.READ)
        def Primary(self) -> "b":
            return True

    class Characteristic(ServiceInterface):
        def __init__(self, uuid: str, service_path: str, flags: List[str], link: GattLink, kind: str):
            super().__init__("org.bluez.GattCharacteristic1")
            self._uuid, self._service, self._flags = uuid, service_path, flags
            self.link, self.kind = link, kind
            self._value = b""

        @dbus_property(access=PropertyAccess.READ)
        def UUID(self) -> "s":
            return self._uuid

        @dbus_property(access=PropertyAccess.READ)
        def Service(self) -> "o":
            return self._service

        @dbus_property(access=PropertyAccess.READ)
        def Flags(self) -> "as":
            return self._flags

        @dbus_property(access=PropertyAccess.READ)
        def Value(self) -> "ay":
            return self._value

        @method()
        def ReadValue(self, options: "a{sv}") -> "ay":
            _mtu_from(self.link, options)
            if self.kind != "info":
                return b""
            off = int(options["offset"].value) if "offset" in options else 0
            return self.link.info_value()[off:]

        @method()
        def WriteValue(self, value: "ay", options: "a{sv}"):
            _mtu_from(self.link, options)
            if self.kind == "commands":
                self.link.on_write(bytes(value))

        @method()
        def StartNotify(self):
            if self.kind == "events" and not self.link.subscribed:
                log.info("phone subscribed")
                self.link.on_subscribe()

        @method()
        def StopNotify(self):
            if self.kind == "events":
                log.info("phone unsubscribed")
                self.link.on_unsubscribe()

        def notify(self, data: bytes) -> None:
            self._value = data
            self.emit_properties_changed({"Value": data})

    class _AdvBase(ServiceInterface):
        def __init__(self, name: str, on_release: Optional[Callable[[], None]] = None):
            super().__init__("org.bluez.LEAdvertisement1")
            self._name = name
            self._on_release = on_release

        @dbus_property(access=PropertyAccess.READ)
        def Type(self) -> "s":
            return "peripheral"

        @dbus_property(access=PropertyAccess.READ)
        def ServiceUUIDs(self) -> "as":
            return [protocol.SERVICE_UUID]

        @method()
        def Release(self):
            log.info("advertisement released by BlueZ")
            if self._on_release is not None:
                self._on_release()

    class Advertisement(_AdvBase):
        """UUID in the advertising data, LocalName (BlueZ moves it to the scan response)."""

        @dbus_property(access=PropertyAccess.READ)
        def LocalName(self) -> "s":
            return self._name

    class UuidOnlyAdvertisement(_AdvBase):
        """Fallback: the 128-bit UUID alone, nothing else to overflow the packet."""

        @dbus_property(access=PropertyAccess.READ)
        def Includes(self) -> "as":
            return []

    return Service, Characteristic, Advertisement, UuidOnlyAdvertisement


def _mtu_from(link: GattLink, options) -> None:
    try:
        if "mtu" in options:
            link.set_mtu(int(options["mtu"].value))
    except (TypeError, ValueError, AttributeError):
        pass


class BluezGattServer:
    """Exports the GATT application + advertisement on BlueZ and keeps them registered.

    run() never gives up on its own: it waits for bluetoothd and its adapter
    (Adapter1; the one btadapter.resolve picked) to exist, retries RegisterApplication / RegisterAdvertisement with backoff,
    and registers again whenever bluetoothd restarts (NameOwnerChanged for
    org.bluez) or the adapter comes back (InterfacesAdded for /org/bluez/<adapter>).
    A phone disconnect (Device1 Connected=false) resets the link's subscription
    even if BlueZ never calls StopNotify, and re-registers the advertisement so
    advertising always resumes. If the system bus itself goes away, run()
    raises and the app's supervisor starts it again.

    About the ObjectManager BlueZ requires at the application root: dbus-next
    answers org.freedesktop.DBus.ObjectManager.GetManagedObjects for any path
    with every exported object below it, so APP_PATH needs no object of its own
    (tests/test_gatt_link.py checks this against the real dbus-next).
    """

    RETRY_MAX = 30.0

    def __init__(self, link: GattLink, adapter: str = "hci0") -> None:
        self.link = link
        self.adapter = adapter
        self.adapter_path = "/org/bluez/" + adapter
        self.name = "WarWalker"
        self.address: Optional[str] = None
        self.registered = False
        self.adv_variant: Optional[str] = None
        self.registrations = 0
        self._bus = None
        self._events = None
        self._adv = None
        self._need: Optional[asyncio.Event] = None
        self._bg: List[asyncio.Future] = []

    # ---------------------------------------------------------------- D-Bus plumbing
    async def _call(self, path: str, interface: str, member: str, signature: str = "", body=None,
                    destination: str = BLUEZ):
        from dbus_next import Message, MessageType
        reply = await self._bus.call(Message(destination=destination, path=path, interface=interface,
                                             member=member, signature=signature, body=body or []))
        if reply.message_type == MessageType.ERROR:
            raise RuntimeError("%s.%s: %s %s" % (interface, member, reply.error_name,
                                                 reply.body[0] if reply.body else ""))
        return reply.body

    async def _managed_objects(self) -> Dict[str, Dict[str, Dict[str, Any]]]:
        return (await self._call("/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"))[0]

    def _export_gatt(self) -> None:
        Service, Characteristic, _, _ = _bluez_classes()
        svc_path = APP_PATH + "/service0"
        self._bus.export(svc_path, Service(protocol.SERVICE_UUID))
        self._events = Characteristic(protocol.EVENTS_UUID, svc_path, ["notify"], self.link, "events")
        commands = Characteristic(protocol.COMMANDS_UUID, svc_path,
                                  ["write", "write-without-response"], self.link, "commands")
        info = Characteristic(protocol.INFO_UUID, svc_path, ["read"], self.link, "info")
        self._bus.export(svc_path + "/char0", self._events)
        self._bus.export(svc_path + "/char1", commands)
        self._bus.export(svc_path + "/char2", info)

    def _notify(self, data: bytes) -> None:
        if self._events is not None:
            self._events.notify(data)

    # ---------------------------------------------------------------- registration
    async def _wait_adapter(self) -> Dict[str, Dict[str, Dict[str, Any]]]:
        objs = await self._managed_objects()
        if ADAPTER_IFACE not in objs.get(self.adapter_path, {}):
            raise RuntimeError("no %s yet (is Bluetooth up? try: sudo rfkill unblock bluetooth)"
                               % self.adapter)
        return objs

    async def _register_adv(self) -> str:
        _, _, Advertisement, UuidOnly = _bluez_classes()
        last: Optional[Exception] = None
        variants = ADV_VARIANTS
        if self.adv_variant in ADV_VARIANTS:  # start with what worked last time
            variants = ADV_VARIANTS[ADV_VARIANTS.index(self.adv_variant):]
        for variant in variants:
            cls = Advertisement if variant == "uuid+name" else UuidOnly
            if self._adv is not None:
                try:
                    self._bus.unexport(ADV_PATH)
                except Exception:
                    pass
            self._adv = cls(self.name, self._on_adv_release)
            self._bus.export(ADV_PATH, self._adv)
            try:
                await self._call(self.adapter_path, "org.bluez.LEAdvertisingManager1",
                                 "RegisterAdvertisement", "oa{sv}", [ADV_PATH, {}])
                self.adv_variant = variant
                return variant
            except RuntimeError as e:
                log.warning("advertisement %s rejected: %s", variant, e)
                last = e
        raise last or RuntimeError("no advertisement variant accepted")

    async def _unregister_quietly(self) -> None:
        for iface, member, path in (("org.bluez.LEAdvertisingManager1", "UnregisterAdvertisement", ADV_PATH),
                                    ("org.bluez.GattManager1", "UnregisterApplication", APP_PATH)):
            try:
                await self._call(self.adapter_path, iface, member, "o", [path])
            except Exception:
                pass

    async def _register(self) -> None:
        from dbus_next import Variant
        await self._wait_adapter()
        props = "org.freedesktop.DBus.Properties"
        await self._call(self.adapter_path, props, "Set", "ssv", [ADAPTER_IFACE, "Powered", Variant("b", True)])
        self.address = (await self._call(self.adapter_path, props, "Get", "ss", [ADAPTER_IFACE, "Address"]))[0].value
        self.name = "WarWalker-" + self.address.replace(":", "")[-4:].upper()
        await self._call(self.adapter_path, props, "Set", "ssv", [ADAPTER_IFACE, "Alias", Variant("s", self.name)])
        await self._unregister_quietly()  # stale registration from before a hiccup
        await self._call(self.adapter_path, "org.bluez.GattManager1", "RegisterApplication",
                         "oa{sv}", [APP_PATH, {}])
        variant = await self._register_adv()
        self.registered = True
        self.registrations += 1
        log.info("GATT service up as %s (%s), advertising %s", self.name, self.address, variant)

    # ---------------------------------------------------------------- signals
    def _kick(self, why: str) -> None:
        log.info("BlueZ: %s", why)
        if self._need is not None:
            self._need.set()

    def _lost(self, why: str) -> None:
        self.registered = False
        if self.link.subscribed:
            self.link.on_unsubscribe()
        self._kick(why + "; will register again")

    def _on_adv_release(self) -> None:
        # BlueZ calls Release when it drops the advertisement because the adapter
        # or bluetoothd is going away; those cases also raise InterfacesRemoved /
        # NameOwnerChanged, which re-register. Re-registering here as well could
        # loop (our own UnregisterAdvertisement may trigger a Release).
        pass

    def _spawn(self, coro) -> None:
        t = asyncio.ensure_future(coro)
        self._bg.append(t)
        t.add_done_callback(lambda f: self._bg.remove(f) if f in self._bg else None)

    def on_signal(self, msg) -> bool:
        """dbus-next message handler. Never consumes the message (returns False)."""
        try:
            member, iface, body = msg.member, msg.interface, msg.body or []
            if iface == "org.freedesktop.DBus" and member == "NameOwnerChanged" and body and body[0] == BLUEZ:
                if body[2]:
                    self._kick("bluetoothd (re)started")
                else:
                    self._lost("bluetoothd stopped")
            elif iface == "org.freedesktop.DBus.ObjectManager" and member == "InterfacesAdded":
                if body[0] == self.adapter_path and ADAPTER_IFACE in body[1]:
                    self._kick("%s appeared" % self.adapter)
            elif iface == "org.freedesktop.DBus.ObjectManager" and member == "InterfacesRemoved":
                if body[0] == self.adapter_path and ADAPTER_IFACE in body[1]:
                    self._lost("%s removed" % self.adapter)
            elif (iface == "org.freedesktop.DBus.Properties" and member == "PropertiesChanged"
                  and body and body[0] == DEVICE_IFACE
                  and (msg.path or "").startswith(self.adapter_path + "/")):
                connected = body[1].get("Connected")
                value = getattr(connected, "value", connected)
                if value is False:
                    self._spawn(self._after_disconnect(msg.path))
        except Exception:
            log.exception("BlueZ signal handler")
        return False

    async def _after_disconnect(self, path: str) -> None:
        log.info("device disconnected: %s", path)
        still = False
        try:
            objs = await self._managed_objects()
            still = any(DEVICE_IFACE in ifs and _v(ifs[DEVICE_IFACE].get("Connected"))
                        for p, ifs in objs.items() if p.startswith(self.adapter_path + "/"))
        except Exception as e:
            log.debug("GetManagedObjects after disconnect: %s", e)
        if not still and self.link.subscribed:
            log.info("no central left: resetting the phone subscription")
            self.link.on_unsubscribe()
        if self.registered:
            try:  # make sure advertising resumes (some kernels stop it on connect)
                await self._call(self.adapter_path, "org.bluez.LEAdvertisingManager1",
                                 "UnregisterAdvertisement", "o", [ADV_PATH])
            except Exception:
                pass
            try:
                await self._register_adv()
            except Exception as e:
                self._lost("could not re-advertise (%s)" % e)

    # ---------------------------------------------------------------- main loop
    async def run(self) -> None:
        from dbus_next import BusType
        from dbus_next.aio import MessageBus

        self._need = asyncio.Event()
        self._bus = await MessageBus(bus_type=BusType.SYSTEM).connect()
        bus = self._bus
        pump = None
        try:
            self._export_gatt()
            bus.add_message_handler(self.on_signal)
            for rule in MATCH_RULES:
                await self._call("/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", "s", [rule],
                                 destination="org.freedesktop.DBus")
            pump = asyncio.ensure_future(self.link.pump(self._notify))
            disconnected = asyncio.ensure_future(bus.wait_for_disconnect())
            backoff = 1.0
            while True:
                self._need.clear()
                try:
                    await self._register()
                    backoff = 1.0
                except Exception as e:
                    self.registered = False
                    log.warning("GATT registration failed: %s (retry in %.0f s)", e, backoff)
                    waiter = asyncio.ensure_future(self._need.wait())
                    done, _ = await asyncio.wait([waiter, disconnected, pump], timeout=backoff,
                                                 return_when=asyncio.FIRST_COMPLETED)
                    waiter.cancel()
                    backoff = min(self.RETRY_MAX, backoff * 2)
                else:
                    waiter = asyncio.ensure_future(self._need.wait())
                    await asyncio.wait([waiter, disconnected, pump], return_when=asyncio.FIRST_COMPLETED)
                    waiter.cancel()
                    await asyncio.sleep(1.0)  # let bluetoothd / the adapter settle
                if disconnected.done():
                    raise RuntimeError("system D-Bus connection lost")
                if pump.done():
                    pump.result()  # re-raise whatever killed the pump
                    raise RuntimeError("GATT pump stopped")
        finally:
            self.registered = False
            if pump is not None:
                pump.cancel()
            for t in list(self._bg):
                t.cancel()
            try:
                bus.disconnect()
            except Exception:
                pass

    def stop(self) -> None:
        if self._bus is not None:
            self._bus.disconnect()


def _v(x):
    return getattr(x, "value", x)
