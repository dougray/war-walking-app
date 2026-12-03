"""WigleWifi-1.6 CSV writer (docs/protocol/wigle-csv.md: the format every WarWalker writer uses).

1.6 adds Frequency (MHz), which is what tells a 6 GHz channel 1 apart from
2.4 GHz channel 1, plus RCOIs and MfgrId (BLE company id).
"""

import os
import platform
import time
from typing import Optional

from . import __version__

CSV_VERSION = "WigleWifi-1.6"
CSV_COLUMNS = ("MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,"
               "CurrentLongitude,AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type")
BLE_AUTH = "Misc [LE]"  # WiGLE's documented form; a passive scan can't learn the device class


def csv_safe(field: str) -> str:
    """Quote a field if it contains a comma, quote, CR or newline (SSIDs can hold any of them)."""
    if any(c in field for c in ',"\n\r'):
        return '"' + field.replace('"', '""') + '"'
    return field


def wigle_time(ts_ms: int) -> str:
    """FirstSeen: yyyy-MM-dd HH:mm:ss in **UTC**.

    WiGLE's CSV spec (https://api.wigle.net/csvFormat.html) says FirstSeen
    "assumes UTC". The Pi runs in America/Chicago, so local time here would put
    every observation 5-6 hours off on WiGLE.
    """
    return time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(ts_ms / 1000.0))


def _hv(v: str) -> str:
    """Pre-header values may not contain commas."""
    return (v or "unknown").replace(",", " ")


def header_line(model: str = "pi-zero-2w") -> str:
    return ("%s,appRelease=WarWalker-Pi-%s,model=%s,release=%s,device=warwalker-scanner,"
            "display=epd2in13_V4,board=%s,brand=WarWalker,star=Sol,body=3,subBody=0\n"
            % (CSV_VERSION, _hv(__version__), _hv(model), _hv(platform.release()),
               _hv(platform.machine())))


def _num(v: Optional[float]) -> str:
    if v is None:
        return "0"
    if isinstance(v, float):
        r = repr(round(v, 7))
        return r
    return str(v)


def _int_or_empty(v: Optional[int]) -> str:
    return str(int(v)) if v else ""


def format_row(mac: str, ssid: str, auth: str, ts_ms: int, channel: Optional[int], rssi: int,
               lat: float, lon: float, alt: Optional[float], acc: Optional[float],
               kind: str = "WIFI", freq: Optional[int] = None, mfr: Optional[int] = None) -> str:
    ble = kind == "BLE"
    return ",".join([
        mac, csv_safe(ssid or ""), csv_safe(auth or ""), wigle_time(ts_ms),
        "" if ble else _int_or_empty(channel),
        "" if ble else _int_or_empty(freq),
        str(int(rssi)), _num(float(lat)), _num(float(lon)),
        _num(float(alt) if alt is not None else 0.0), _num(float(acc) if acc is not None else 0.0),
        "",                                                     # RCOIs: not read
        str(int(mfr)) if (ble and mfr is not None) else "",     # MfgrId
        kind,
    ]) + "\n"


class WigleCsvWriter:
    """Appends rows to one session file. Rows without a location are not written
    (WiGLE rejects them; the phone geotags those from its own GPS instead)."""

    def __init__(self, path: str, model: str = "pi-zero-2w") -> None:
        self.path = path
        self.rows = 0
        if os.path.exists(path) and os.path.getsize(path) > 0:
            with open(path, encoding="utf-8", errors="replace") as f:
                first = f.readline()
            if not first.startswith(CSV_VERSION + ","):
                # an older-format file under the same session name: keep it aside
                os.replace(path, path[:-4] + ".old-format.csv" if path.endswith(".csv") else path + ".old")
        new = not os.path.exists(path) or os.path.getsize(path) == 0
        self._f = open(path, "a", encoding="utf-8", newline="")
        if new:
            self._f.write(header_line(model))
            self._f.write(CSV_COLUMNS + "\n")
            self._f.flush()
        else:
            with open(path, encoding="utf-8", newline="") as f:
                self.rows = max(0, sum(1 for _ in f) - 2)

    def write(self, mac: str, ssid: str, auth: str, ts_ms: int, channel: Optional[int], rssi: int,
              lat: Optional[float], lon: Optional[float], alt: Optional[float],
              acc: Optional[float], kind: str = "WIFI", freq: Optional[int] = None,
              mfr: Optional[int] = None) -> bool:
        if lat is None or lon is None:
            return False
        self._f.write(format_row(mac, ssid, auth, ts_ms, channel, rssi, lat, lon, alt, acc, kind,
                                 freq=freq, mfr=mfr))
        self.rows += 1
        return True

    def flush(self) -> None:
        self._f.flush()
        try:
            os.fsync(self._f.fileno())
        except OSError:
            pass

    def close(self) -> None:
        if not self._f.closed:
            self.flush()
            self._f.close()
