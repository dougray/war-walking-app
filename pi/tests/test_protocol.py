import json

import pytest

from warwalker_scanner import protocol
from warwalker_scanner.protocol import (ProtocolError, Reassembler, chunk, chunk_size_for_mtu, encode,
                                        validate_command)

# Verbatim from the spec, "Scanner <-> phone Bluetooth protocol (v1)".
SPEC_EVENTS = r"""
{"t":"hello","seq":0,"proto":1,"fw":"0.1.0","model":"pi-zero-2w","bands":["2.4","5","6","ble"],"gps":true,"compass":true,"session":null}
{"t":"wifi","seq":12,"ts":1793975400123,"bssid":"aa:bb:cc:dd:ee:ff","ssid":"Home","auth":"[WPA2-PSK-CCMP][ESS]","freq":5180,"ch":36,"rssi":-67,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0}
{"t":"ble","seq":13,"ts":1793975400200,"mac":"11:22:33:44:55:66","name":"Fitbit","rssi":-80,"mfr":224,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0}
{"t":"status","seq":14,"ts":1793975401000,"bat":78,"charging":false,"gps":{"fix":3,"sats":9,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0,"hdop":0.9,"speed":2.8,"course":312.0},"heading":312.0,"radios":{"2.4":201,"5":148,"6":9,"ble":54},"adapter":true,"rows":1203,"session":"2026-11-06T08-15-02","page":"compass"}
{"t":"mark","seq":15,"ts":1793975402000,"lat":30.27903,"lon":-97.73863}
{"t":"ended","seq":16,"session":"2026-11-06T08-15-02","rows":1203,"file":"WigleWifi_2026-11-06T08-15-02.csv"}
""".strip().splitlines()

SPEC_COMMANDS = r"""
{"cmd":"start","session":"2026-11-06T08-15-02"}
{"cmd":"stop"}
{"cmd":"replay","from":1180}
{"cmd":"route","name":"Fresh 5k","points":[[30.27,-97.73],[30.28,-97.73]],"turns":[{"lat":30.28,"lon":-97.73,"dir":"right","street":"Elm St"}]}
{"cmd":"streets","scanned":[[[30.27,-97.73],[30.28,-97.73]]],"fresh":[[[30.27,-97.74],[30.28,-97.74]]]}
{"cmd":"stats","dist":3410,"moving":1457,"pace":352,"hr":152,"fresh":0.71,"newNets":38}
{"cmd":"settings","flip":false,"fields":["dist","time","pace","hr","elev","heading","wifi","ble","new","fresh"],"bands":{"2.4":true,"5":true,"6":true,"ble":true}}
{"cmd":"time","ts":1793975400000}
""".strip().splitlines()


def test_uuids():
    assert protocol.SERVICE_UUID == "7a1e0001-5c4e-4d2b-9a8f-3b2a1c0d9e01"
    assert protocol.EVENTS_UUID == "7a1e0002-5c4e-4d2b-9a8f-3b2a1c0d9e01"
    assert protocol.COMMANDS_UUID == "7a1e0003-5c4e-4d2b-9a8f-3b2a1c0d9e01"
    assert protocol.INFO_UUID == "7a1e0004-5c4e-4d2b-9a8f-3b2a1c0d9e01"


@pytest.mark.parametrize("line", SPEC_EVENTS)
@pytest.mark.parametrize("size", [1, 20, 182, 509])
def test_spec_events_roundtrip_chunked(line, size):
    msg = json.loads(line)
    data = encode(msg)
    assert data.endswith(b"\n") and data.count(b"\n") == 1
    pieces = chunk(data, size)
    assert all(len(p) <= size for p in pieces)
    r = Reassembler()
    out = []
    for p in pieces:
        out += r.feed(p)
    assert out == [msg]
    # compact encoding reproduces the spec text byte for byte
    assert data.decode() == line + "\n"


@pytest.mark.parametrize("line", SPEC_COMMANDS)
def test_spec_commands_validate_and_roundtrip(line):
    msg = json.loads(line)
    r = Reassembler()
    out = []
    for p in chunk(encode(msg), 20):
        out += r.feed(p)
    assert out == [msg]
    v = validate_command(out[0])
    assert v["cmd"] == msg["cmd"]
    for k, val in msg.items():
        if k in ("cmd",):
            continue
        assert v[k] == val, k


def test_many_messages_in_one_write_and_split_utf8():
    msgs = [{"t": "wifi", "seq": i, "ssid": "Café ☕"} for i in range(5)]
    blob = b"".join(encode(m) for m in msgs)
    r = Reassembler()
    out = []
    # 7-byte chunks split multi-byte UTF-8 sequences; bytes are joined before decoding
    for p in chunk(blob, 7):
        out += r.feed(p)
    assert out == msgs


def test_reassembler_skips_garbage_and_blank_lines():
    r = Reassembler()
    out = r.feed(b'not json\n\n{"cmd":"stop"}\r\n[1,2]\n{"cmd":')
    assert out == [{"cmd": "stop"}]
    assert r.errors == 2
    assert r.feed(b'"stop"}\n') == [{"cmd": "stop"}]


def test_reassembler_buffer_cap():
    r = Reassembler()
    r.feed(b"x" * (Reassembler.MAX_BUFFER + 10))
    # still inside the over-long line: dropped up to its newline, then back to normal
    assert r.feed(b'{"cmd":"start"}\n{"cmd":"stop"}\n') == [{"cmd": "stop"}]


def test_chunk_size_for_mtu():
    assert chunk_size_for_mtu(None) == 20
    assert chunk_size_for_mtu(23) == 20
    assert chunk_size_for_mtu(185) == 182
    assert chunk_size_for_mtu(517) == 509


@pytest.mark.parametrize("bad", [
    {"cmd": "nope"}, {"nocmd": 1}, {"cmd": "replay", "from": -1}, {"cmd": "replay", "from": "3"},
    {"cmd": "route", "points": [[91, 0]]}, {"cmd": "route", "points": "x"},
    {"cmd": "time"}, {"cmd": "settings", "fields": "dist"}, {"cmd": "stats", "hr": "fast"},
])
def test_bad_commands_rejected(bad):
    with pytest.raises(ProtocolError):
        validate_command(bad)


def test_ascii_unsafe_values_stay_utf8():
    assert encode({"ssid": "é"}) == '{"ssid":"é"}\n'.encode("utf-8")


# ------------------------------------------------ shared fixtures (docs/protocol/fixtures)
import os as _os

FIXTURES = _os.path.join(_os.path.dirname(__file__), "..", "..", "docs", "protocol", "fixtures")


def _fixture(name):
    import pytest
    p = _os.path.join(FIXTURES, name)
    if not _os.path.exists(p):
        pytest.skip("docs/protocol/fixtures not present")
    return p


def test_fixture_line_cap_one_chunk_and_many():
    from warwalker_scanner.protocol import chunk
    at = open(_fixture("line-at-cap.jsonl"), "rb").read()
    over = open(_fixture("line-over-cap.jsonl"), "rb").read()
    assert len(at.rstrip(b"\n")) == 65536 and len(over.rstrip(b"\n")) == 65537
    nxt = b'{"cmd":"stop"}\n'
    for size in (len(at) + len(over) + len(nxt), 20, 185, 509):   # one write, or chunked
        r = Reassembler()
        got = []
        for c in chunk(at + over + nxt, size):
            got.extend(r.feed(c))
        assert [g["cmd"] for g in got] == ["streets", "stop"], size
        assert validate_command(got[0])["cmd"] == "streets"


def test_fixture_stream_chunks_reassemble_exactly():
    import json as _json
    lines = [_json.loads(l) for l in open(_fixture("stream.jsonl"), encoding="utf-8") if l.strip()]
    for name in ("stream-chunks-20.hex", "stream-chunks-185.hex"):
        r = Reassembler()
        got = []
        for h in open(_fixture(name)):
            if h.strip():
                got.extend(r.feed(bytes.fromhex(h.strip())))
        assert got == lines and r.pending() == 0


def test_fixture_commands_validate():
    import json as _json
    for l in open(_fixture("commands.jsonl"), encoding="utf-8"):
        if l.strip():
            validate_command(_json.loads(l))
