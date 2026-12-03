# WiGLE CSV: WigleWifi-1.6

**Decision (2026-11-10): every WarWalker writer (iPhone, Android, Pi, Mac stand-in)
writes WigleWifi-1.6.** The iPhone app switched on 2026-11-10 (`ios/Shared/WigleCSV.swift`).
Android and the Pi should match this file exactly.

## Why 1.6

WigleWifi-1.4 has no Frequency column. Wi-Fi 6E channel numbers overlap the 2.4 GHz
and 5 GHz ones (6 GHz channel 1 is 5955 MHz, 2.4 GHz channel 1 is 2412 MHz), so a 1.4
row cannot say which band a 6 GHz network was on. 1.6 adds `Frequency` (MHz).

Is 1.6 accepted? Yes, according to everything that can be checked without uploading:

- WiGLE's format page, https://api.wigle.net/csvFormat.html, is titled "WiGLE CSV
  Format v1.6". It gives the same pre-header and the same 14 columns as below.
- WiGLE's own Android app (github.com/wiglenet/wigle-wifi-wardriving, master
  `ea31afb`, 2026-11-09) writes exactly this header. See
  `ObservationUploader.java` `CSV_COLUMN_HEADERS`. The app posts to the same
  `/api/v2/file/upload` endpoint we use.
- The swagger for `POST /api/v2/file/upload` lists "WiGLE WiFi Wardriving" files.

Not verified: no live upload of a 1.6 file from WarWalker has been made yet. Check
the first real upload's transaction (History > the run > WiGLE status).

## Exact format

Encoding is UTF-8. Lines end in `\n`. Fields are separated by `,`. A field that
holds `,`, `"`, CR or LF is wrapped in `"…"`, with each `"` inside doubled.

Line 1 is the pre-header. Its fields are fixed, in this order, as `key=value`. Any
`,` inside a value must be replaced, for example with a space.

```
WigleWifi-1.6,appRelease=<app>,model=<model>,release=<os version>,device=<device>,display=<display>,board=<board>,brand=<brand>,star=Sol,body=3,subBody=0
```

Line 2 is the column header. Copy it exactly:

```
MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,CurrentLongitude,AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type
```

| Column | Wi-Fi | BLE |
|---|---|---|
| MAC | BSSID, lowercase `aa:bb:…` | device address, lowercase |
| SSID | SSID (empty for a hidden network) | advertised name (may be empty) |
| AuthMode | Android capabilities style, e.g. `[WPA2-PSK-CCMP][ESS]` | `Misc [LE]` (the form WiGLE's docs use; a passive scan can't learn the device class) |
| FirstSeen | time of this observation, `yyyy-MM-dd HH:mm:ss`, **UTC** | same |
| Channel | channel number; empty if unknown | empty |
| Frequency | centre frequency in MHz; empty if unknown | empty. WiGLE's app writes the BT device-class code here, and we don't have one. |
| RSSI | dBm, integer | dBm, integer |
| CurrentLatitude / CurrentLongitude | decimal degrees | same |
| AltitudeMeters / AccuracyMeters | metres | same |
| RCOIs | empty (Passpoint RCOIs: we don't read them) | empty |
| MfgrId | empty | Bluetooth SIG company id, decimal (e.g. 76 = Apple); empty if none |
| Type | `WIFI` | `BLE` |

Numbers are written as the shortest decimal that round-trips, with at least one
decimal place (`151.2`, `162.0`, `30.2672`). WiGLE's app drops the `.0`, and the
server accepts either. Never write rows without a location: WiGLE rejects them,
and the phone places those rows using its own GPS.

How WiGLE's own app differs, and why both forms are fine: its BLE rows put the
device-class name in AuthMode (`Misc`, `Uncategorized`, …) and the class code
(7936 = uncategorized) in Frequency. WiGLE's docs show `Misc [LE]` with Frequency
empty. The server takes both, so we follow the docs.

Frequency to channel, as in WiGLE's app (`Network.channelForWiFiFrequencyMhz`):
2484 → 14. Below 2484: (f − 2407) / 5. 4910–4980: (f − 4000) / 5.
Below 5925: (f − 5000) / 5. 5935 → 2. Up to 7125: (f − 5950) / 5.

## Example file

```
WigleWifi-1.6,appRelease=WarWalker-iOS-0.1.0,model=iPhone17 1,release=27.0,device=WarWalker-3F2A,display=iOS 27.0,board=pi-zero-2w,brand=Apple,star=Sol,body=3,subBody=0
MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,CurrentLongitude,AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type
a0:b1:c2:d3:e4:f5,HomeNet,[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS],2026-11-06 14:30:00,6,2437,-58,30.2672,-97.7431,151.2,4.5,,,WIFI
a0:b1:c2:d3:e4:f6,HomeNet-5G,[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS],2026-11-06 14:30:00,36,5180,-66,30.2672,-97.7431,151.2,4.5,,,WIFI
a0:b1:c2:d3:e4:f7,HomeNet-6E,[RSN-SAE-CCMP][ESS],2026-11-06 14:30:00,1,5955,-71,30.2672,-97.7431,151.2,4.5,,,WIFI
a0:b1:c2:d3:e4:f8,"Cafe, Guest",[RSN-SAE-CCMP][ESS],2026-11-06 14:30:01,33,6115,-74,30.2672,-97.7431,151.2,4.5,,,WIFI
f4:5c:89:aa:bb:cc,Demo Watch,Misc [LE],2026-11-06 14:30:02,,,-64,30.2672,-97.7431,151.2,4.5,,76,BLE
c0:ff:ee:00:00:01,,Misc [LE],2026-11-06 14:30:02,,,-90,30.2672,-97.7431,151.2,4.5,,,BLE
```

The rows above are, in order:

1. Wi-Fi 2.4 GHz, channel 6
2. Wi-Fi 5 GHz, channel 36
3. Wi-Fi 6 GHz, channel 1. The Frequency (5955) is what tells it apart from 2.4 GHz channel 1.
4. Wi-Fi 6 GHz, channel 33, with an SSID that needs quoting
5. BLE with Apple manufacturer data
6. BLE with no name and no manufacturer data

The iOS unit tests `WigleCSVTests` check these exact bytes.

## For the other writers

- **Pi** (`pi/warwalker_scanner/csvlog.py`, currently 1.4): switch the header and
  rows to the above. Add the `freq` from the scan and, for BLE, `mfr`. FirstSeen is
  already UTC as of the in-progress change.
- **Android**: match this file, including UTC FirstSeen.
- Readers (the iOS resume path, `WigleCSV.parseRows`) accept both 1.4 and 1.6 by
  column name.
