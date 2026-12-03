"""Scanner <-> phone Bluetooth protocol v1 (see docs/protocol/ble-v1.md).

UTF-8 JSON, one object per message, each terminated by "\\n". A message may be
split across several notifications/writes; the receiver appends bytes and
splits on "\\n". This module is transport-free so it can be unit tested.
"""

import json
from typing import Any, Dict, Iterator, List, Optional

PROTO_VERSION = 1
UUID_SUFFIX = "-5c4e-4d2b-9a8f-3b2a1c0d9e01"
SERVICE_UUID = "7a1e0001" + UUID_SUFFIX
EVENTS_UUID = "7a1e0002" + UUID_SUFFIX     # notify, scanner -> phone
COMMANDS_UUID = "7a1e0003" + UUID_SUFFIX   # write / write-without-response, phone -> scanner
INFO_UUID = "7a1e0004" + UUID_SUFFIX       # read: the hello object

EVENT_TYPES = ("hello", "wifi", "ble", "status", "mark", "ended")
COMMANDS = ("start", "stop", "replay", "route", "streets", "stats", "settings", "time")

# ATT notifications carry at most MTU-3 bytes. 20 is what every link allows
# (default MTU 23); once the central tells us its MTU we use more.
DEFAULT_CHUNK = 20
MAX_CHUNK = 509


def encode(msg: Dict[str, Any]) -> bytes:
    """One message -> compact UTF-8 JSON + newline. Non-ASCII stays UTF-8 (not \\u escapes)."""
    return (json.dumps(msg, separators=(",", ":"), ensure_ascii=False, allow_nan=False) + "\n").encode("utf-8")


def chunk(data: bytes, size: int) -> List[bytes]:
    """Split bytes into pieces of at most `size` bytes (UTF-8 sequences may be split;
    the receiver reassembles bytes before decoding, so that is fine)."""
    if size < 1:
        raise ValueError("chunk size must be >= 1")
    return [data[i:i + size] for i in range(0, len(data), size)] or [b""]


def chunk_size_for_mtu(mtu: Optional[int]) -> int:
    if not mtu or mtu < 23:
        return DEFAULT_CHUNK
    return max(DEFAULT_CHUNK, min(MAX_CHUNK, int(mtu) - 3))


class ProtocolError(ValueError):
    pass


class Reassembler:
    """Collects byte chunks and yields complete decoded JSON objects.

    No line may be longer than MAX_LINE bytes (not counting the "\n";
    docs/protocol/NOTES.md "Line size"). A longer line is dropped whether it
    arrives in one chunk or many, and the next line still comes through.
    """

    MAX_LINE = 64 * 1024
    MAX_BUFFER = MAX_LINE  # kept for callers that read the old name

    def __init__(self) -> None:
        self._buf = bytearray()
        self._discarding = False  # inside an over-long line: drop bytes up to the next "\n"
        self.errors = 0

    def feed(self, data: bytes) -> List[Dict[str, Any]]:
        out: List[Dict[str, Any]] = []
        data = bytes(data)
        if self._discarding:
            i = data.find(b"\n")
            if i < 0:
                return out
            data = data[i + 1:]
            self._discarding = False
        self._buf.extend(data)
        while True:
            i = self._buf.find(b"\n")
            if i < 0:
                break
            line = bytes(self._buf[:i])
            del self._buf[:i + 1]
            if len(line) > self.MAX_LINE:
                self.errors += 1
                continue
            line = line.strip(b"\r ")
            if not line:
                continue
            try:
                obj = json.loads(line.decode("utf-8"))
            except (UnicodeDecodeError, ValueError):
                self.errors += 1
                continue
            if isinstance(obj, dict):
                out.append(obj)
            else:
                self.errors += 1
        if len(self._buf) > self.MAX_LINE:  # a line that is already too long: drop the rest of it
            self._buf.clear()
            self._discarding = True
            self.errors += 1
        return out

    def pending(self) -> int:
        return len(self._buf)

    def reset(self) -> None:
        self._buf.clear()
        self._discarding = False


def _num(v: Any, name: str, allow_none: bool = False) -> Optional[float]:
    if v is None and allow_none:
        return None
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        raise ProtocolError("%s must be a number" % name)
    return v


def _point_list(v: Any, name: str) -> List[List[float]]:
    if not isinstance(v, list):
        raise ProtocolError("%s must be a list of [lat, lon]" % name)
    pts = []
    for p in v:
        if not (isinstance(p, (list, tuple)) and len(p) >= 2):
            raise ProtocolError("%s: bad point %r" % (name, p))
        lat, lon = _num(p[0], name), _num(p[1], name)
        if not (-90 <= lat <= 90 and -180 <= lon <= 180):
            raise ProtocolError("%s: point out of range %r" % (name, p))
        pts.append([float(lat), float(lon)])
    return pts


def validate_command(msg: Dict[str, Any]) -> Dict[str, Any]:
    """Check a decoded command and return a normalized copy. Raises ProtocolError."""
    if not isinstance(msg, dict):
        raise ProtocolError("command must be an object")
    cmd = msg.get("cmd")
    if cmd not in COMMANDS:
        raise ProtocolError("unknown cmd %r" % (cmd,))
    out: Dict[str, Any] = {"cmd": cmd}
    if cmd == "start":
        s = msg.get("session")
        if s is not None and not isinstance(s, str):
            raise ProtocolError("session must be a string")
        out["session"] = s
    elif cmd == "replay":
        f = msg.get("from", 0)
        if isinstance(f, bool) or not isinstance(f, int) or f < 0:
            raise ProtocolError("from must be a non-negative integer")
        out["from"] = f
    elif cmd == "route":
        out["name"] = str(msg.get("name") or "")
        out["points"] = _point_list(msg.get("points", []), "points")
        turns = []
        for t in msg.get("turns", []) or []:
            if not isinstance(t, dict):
                raise ProtocolError("turn must be an object")
            lat, lon = _num(t.get("lat"), "turn.lat"), _num(t.get("lon"), "turn.lon")
            turns.append({"lat": float(lat), "lon": float(lon),
                          "dir": str(t.get("dir") or "straight"),
                          "street": str(t.get("street") or "")})
        out["turns"] = turns
    elif cmd == "streets":
        for key in ("scanned", "fresh"):
            lines = msg.get(key, []) or []
            if not isinstance(lines, list):
                raise ProtocolError("%s must be a list of polylines" % key)
            out[key] = [_point_list(line, key) for line in lines]
        # Optional extension: a phone with more street lines than fit in one
        # 64 KB message sends the first part plain (replace) and the rest with
        # "append": true, each message a complete JSON object.
        if msg.get("append"):
            out["append"] = True
    elif cmd == "stats":
        # lat / lon / acc: optional phone position for scanners without GPS
        # (pi/README.md, "Phone link extensions")
        for key in ("dist", "moving", "pace", "hr", "fresh", "newNets", "lat", "lon", "acc"):
            if key in msg:
                out[key] = _num(msg[key], key, allow_none=True)
    elif cmd == "settings":
        if "flip" in msg:
            out["flip"] = bool(msg["flip"])
        if "fields" in msg:
            fields = msg["fields"]
            if not isinstance(fields, list) or not all(isinstance(f, str) for f in fields):
                raise ProtocolError("fields must be a list of strings")
            out["fields"] = fields[:10]
        if "bands" in msg:
            bands = msg["bands"]
            if not isinstance(bands, dict):
                raise ProtocolError("bands must be an object")
            out["bands"] = {k: bool(v) for k, v in bands.items() if k in ("2.4", "5", "6", "ble")}
        if "units" in msg:  # optional extension: "km" (default) or "mi"
            out["units"] = "mi" if msg["units"] == "mi" else "km"
    elif cmd == "time":
        ts = _num(msg.get("ts"), "ts")
        out["ts"] = int(ts)
    return out


def iter_frames(msgs: List[Dict[str, Any]], size: int) -> Iterator[bytes]:
    for m in msgs:
        for c in chunk(encode(m), size):
            yield c
