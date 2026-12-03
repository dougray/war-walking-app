"""Wi-Fi scanning with `iw dev <iface> scan` and a parser for its text output.

The parser turns each BSS block into a WifiBss with a WiGLE-style AuthMode
string (the same bracket format Android's ScanResult.capabilities uses, which
is what WiGLE expects in a WigleWifi CSV), e.g.

    [WPA2-PSK-CCMP][ESS]        WPA2 personal
    [WPA3-SAE-CCMP][ESS]        WPA3 personal
    [WPA2-PSK-CCMP][WPA3-SAE-CCMP][ESS]   WPA2/WPA3 transition
    [WEP][ESS]                  WEP (privacy bit, no RSN/WPA IE)
    [ESS]                       open
"""

import asyncio
import logging
import os
import re
import time
from dataclasses import dataclass, field
from typing import Awaitable, Callable, Dict, List, Optional

log = logging.getLogger(__name__)


@dataclass
class WifiBss:
    bssid: str
    ssid: str = ""
    freq: int = 0
    channel: int = 0
    rssi: int = -100
    auth: str = "[ESS]"
    age_ms: Optional[int] = None
    capabilities: List[str] = field(default_factory=list)

    @property
    def band(self) -> str:
        return band_for_freq(self.freq)


def freq_to_channel(freq: float) -> int:
    f = int(round(freq))
    if f == 2484:
        return 14
    if 2412 <= f <= 2472:
        return (f - 2407) // 5
    if f == 5935:  # 6 GHz channel 2 is the odd one out
        return 2
    if 5955 <= f <= 7115:
        return (f - 5950) // 5
    if 5150 <= f <= 5925:
        return (f - 5000) // 5
    if 4910 <= f <= 4980:
        return (f - 4000) // 5
    if 58320 <= f <= 70200:  # 60 GHz, never on our hardware but cheap to support
        return (f - 56160) // 2160
    return 0


def band_for_freq(freq: float) -> str:
    if freq < 3000:
        return "2.4"
    if freq < 5925:
        return "5"
    return "6"


_BSS_RE = re.compile(r"^BSS ([0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5})")
_HEX_ESC = re.compile(rb"\\x([0-9a-fA-F]{2})")


def unescape_ssid(raw: str) -> str:
    """Undo iw's SSID escaping (non-printables, edge spaces and backslashes as \\xNN).

    The bytes are decoded as UTF-8 (iw escapes every byte >= 0x7f, so UTF-8
    names arrive as escapes). An SSID that is empty or all NUL bytes is a
    hidden network and becomes "" (WiGLE's convention).
    """
    data = _HEX_ESC.sub(lambda m: bytes([int(m.group(1), 16)]), raw.encode("utf-8", "surrogateescape"))
    if not data or all(b == 0 for b in data):
        return ""
    return data.decode("utf-8", errors="replace")


def _cipher_names(text: str) -> List[str]:
    out = []
    for tok in text.split():
        tok = tok.strip()
        if tok:
            out.append(tok.upper())
    return out


def _auth_mode(rsn: Optional[Dict[str, List[str]]], wpa: Optional[Dict[str, List[str]]],
               privacy: bool, ess: bool, ibss: bool, wps: bool) -> str:
    parts: List[str] = []

    def ciphers(ie: Dict[str, List[str]]) -> str:
        c = ie.get("pairwise") or ie.get("group") or []
        c = [x for x in c if x not in ("USE-GROUP",)]
        return "+".join(c) if c else "CCMP"

    if wpa is not None:
        suites = wpa.get("auth") or ["PSK"]
        kind = "EAP" if any("802.1X" in s for s in suites) else "PSK"
        parts.append("[WPA-%s-%s]" % (kind, ciphers(wpa)))
    if rsn is not None:
        suites = rsn.get("auth") or ["PSK"]
        c = ciphers(rsn)
        names = set()
        for s in suites:
            su = s.upper()
            if "SAE" in su:
                names.add("WPA3-SAE")
            elif "OWE" in su:
                names.add("OWE")
            elif "SUITEB" in su or "SUITE-B" in su or "802.1X/SUITE" in su:
                names.add("WPA3-EAP")
            elif "802.1X" in su:
                names.add("WPA3-EAP" if "SHA-384" in su else "WPA2-EAP")
            elif "PSK" in su:
                names.add("WPA2-PSK")
            elif "FILS" in su:
                names.add("WPA2-EAP")
        order = ["WPA2-PSK", "WPA2-EAP", "WPA3-SAE", "WPA3-EAP"]
        for n in order:
            if n in names:
                parts.append("[%s-%s]" % (n, c))
        if "OWE" in names:
            parts.append("[RSN-OWE-%s]" % c)
        if not names:
            parts.append("[WPA2-%s]" % c)
    if rsn is None and wpa is None and privacy:
        parts.append("[WEP]")
    if ess:
        parts.append("[ESS]")
    elif ibss:
        parts.append("[IBSS]")
    if wps:
        parts.append("[WPS]")
    return "".join(parts)


def parse_iw_scan(text: str) -> List[WifiBss]:
    """Parse the full stdout of `iw dev <iface> scan` into a list of BSSes."""
    results: List[WifiBss] = []
    blocks: List[List[str]] = []
    for line in text.splitlines():
        if _BSS_RE.match(line):
            blocks.append([line])
        elif blocks:
            blocks[-1].append(line)
    for block in blocks:
        bss = _parse_block(block)
        if bss is not None:
            results.append(bss)
    return results


def _parse_block(lines: List[str]) -> Optional[WifiBss]:
    m = _BSS_RE.match(lines[0])
    if not m:
        return None
    bss = WifiBss(bssid=m.group(1).lower())
    ssid_seen = False
    caps: List[str] = []
    rsn: Optional[Dict[str, List[str]]] = None
    wpa: Optional[Dict[str, List[str]]] = None
    wps = False
    current: Optional[Dict[str, List[str]]] = None
    ds_channel = None
    for raw in lines[1:]:
        line = raw.strip()
        if not line:
            continue
        # Top-level IE lines start with exactly one tab; continuation lines with
        # "\t\t * ". A new top-level key ends the current RSN/WPA section.
        top = raw.startswith("\t") and not raw.startswith("\t\t")
        if top:
            current = None
        if top and line.startswith("RSN:"):
            rsn = {}
            current = rsn
            line = line[4:].strip()
        elif top and line.startswith("WPA:"):
            wpa = {}
            current = wpa
            line = line[4:].strip()
        elif top and line.startswith("WPS:"):
            wps = True
            continue
        if current is not None and line.startswith("*"):
            item = line.lstrip("* ").strip()
            if item.startswith("Group cipher:"):
                current["group"] = _cipher_names(item.split(":", 1)[1])
            elif item.startswith("Pairwise ciphers:"):
                current["pairwise"] = _cipher_names(item.split(":", 1)[1])
            elif item.startswith("Authentication suites:"):
                current["auth"] = item.split(":", 1)[1].split()
            continue
        if not top:
            continue
        if line.startswith("freq:"):
            try:
                bss.freq = int(round(float(line.split(":", 1)[1].split()[0])))
            except (ValueError, IndexError):
                pass
        elif line.startswith("signal:"):
            try:
                bss.rssi = int(round(float(line.split(":", 1)[1].split()[0])))
            except (ValueError, IndexError):
                pass
        elif line.startswith("last seen:") and line.endswith("ago"):
            try:
                bss.age_ms = int(line.split(":", 1)[1].split()[0])
            except (ValueError, IndexError):
                pass
        elif line.startswith("capability:"):
            caps = [c for c in line.split(":", 1)[1].split() if not c.startswith("(")]
        elif raw.startswith("\tSSID:") and not ssid_seen:
            ssid_seen = True
            value = raw[len("\tSSID:"):]
            if value.startswith(" "):
                value = value[1:]
            bss.ssid = unescape_ssid(value)
        elif line.startswith("DS Parameter set: channel"):
            try:
                ds_channel = int(line.rsplit(" ", 1)[1])
            except ValueError:
                pass
    bss.capabilities = caps
    bss.channel = freq_to_channel(bss.freq) if bss.freq else (ds_channel or 0)
    bss.auth = _auth_mode(rsn, wpa, "Privacy" in caps, "ESS" in caps, "IBSS" in caps, wps)
    return bss


# --------------------------------------------------------------------------- runners

IwRunner = Callable[[str], Awaitable[str]]


async def run_iw_scan(iface: str, passive: bool = False, timeout: float = 20.0) -> str:
    """Run `iw dev <iface> scan` (needs CAP_NET_ADMIN) and return stdout."""
    args = ["iw", "dev", iface, "scan"]
    if passive:
        args.append("passive")
    proc = await asyncio.create_subprocess_exec(
        *args, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    try:
        out, err = await asyncio.wait_for(proc.communicate(), timeout)
    except asyncio.TimeoutError:
        proc.kill()
        raise RuntimeError("iw scan on %s timed out" % iface)
    if proc.returncode != 0:
        raise RuntimeError("iw scan on %s failed: %s" % (iface, err.decode(errors="replace").strip()))
    return out.decode("utf-8", errors="surrogateescape")


async def ip_link_up(iface: str) -> bool:
    """`ip link set <iface> up` (needs CAP_NET_ADMIN). True on success.

    wlan1 is kept away from NetworkManager (install.sh), so nothing else ever
    brings it up: after boot and after every re-plug it is DOWN and `iw scan`
    fails with "Network is down (-100)" until this runs.
    """
    try:
        proc = await asyncio.create_subprocess_exec(
            "ip", "link", "set", iface, "up",
            stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE)
        _, err = await asyncio.wait_for(proc.communicate(), 10.0)
    except (OSError, asyncio.TimeoutError) as e:
        log.warning("ip link set %s up: %s", iface, e)
        return False
    if proc.returncode != 0:
        log.warning("ip link set %s up failed: %s", iface, err.decode(errors="replace").strip())
        return False
    log.info("%s brought up", iface)
    return True


def is_link_down_error(e: BaseException) -> bool:
    """`iw` reports a DOWN interface as "command failed: Network is down (-100)"."""
    text = str(e)
    return "(-100)" in text or "Network is down" in text or "ENETDOWN" in text


def iface_present(iface: str) -> bool:
    return os.path.exists("/sys/class/net/%s" % iface)


class WifiScanner:
    """Scans one interface in a loop and hands each fresh result list to a callback."""

    def __init__(self, iface: str, runner: IwRunner = run_iw_scan,
                 interval: float = 1.0, max_age_ms: int = 15000,
                 bands: Optional[set] = None,
                 present: Callable[[str], bool] = iface_present,
                 link_up: Callable[[str], Awaitable[bool]] = ip_link_up):
        self.iface = iface
        self.runner = runner
        self.interval = interval
        self.max_age_ms = max_age_ms
        self.bands = bands  # None = all
        self.present = present
        self.link_up = link_up
        self.link_ups = 0
        self._last_up = -1e9
        self.ok = False
        self.last_counts: Dict[str, int] = {}
        self._stop = False
        self._missing_logged = False

    async def scan_once(self) -> List[WifiBss]:
        text = await self.runner(self.iface)
        out = []
        for b in parse_iw_scan(text):
            if b.age_ms is not None and b.age_ms > self.max_age_ms:
                continue  # stale entry from the kernel's BSS cache
            if self.bands is not None and b.band not in self.bands:
                continue
            out.append(b)
        counts: Dict[str, int] = {}
        for b in out:
            counts[b.band] = counts.get(b.band, 0) + 1
        self.last_counts = counts
        return out

    async def run(self, on_results: Callable[[str, List[WifiBss]], None]) -> None:
        backoff = self.interval
        while not self._stop:
            if not self.present(self.iface):
                if self.ok or not self._missing_logged:
                    log.warning("%s: no such interface, waiting for it", self.iface)
                    self._missing_logged = True
                self.ok = False
                await asyncio.sleep(5.0)
                continue
            try:
                results = await self.scan_once()
                self.ok = True
                backoff = self.interval
                on_results(self.iface, results)
            except Exception as e:  # busy (-16), down (-100), adapter unplugged, ...
                self.ok = False
                now = time.monotonic()
                if is_link_down_error(e) and now - self._last_up > 10.0:
                    self._last_up = now  # at most one quick retry per 10 s (rfkill, ...)
                    self.link_ups += 1
                    if await self.link_up(self.iface):
                        await asyncio.sleep(0.5)
                        continue  # scan again right away
                log.warning("%s", e)
                backoff = min(10.0, backoff * 2 + 0.5)
            await asyncio.sleep(backoff)

    def stop(self) -> None:
        self._stop = True
