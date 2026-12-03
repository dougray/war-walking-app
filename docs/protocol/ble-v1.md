# Scanner <-> phone Bluetooth protocol (v1)

The wire protocol between the WarWalker scanner (Pi, or the Mac stand-in) and
the phone apps (iPhone, Android). Implementation notes are in `NOTES.md`, golden
fixtures in `fixtures/`, the CSV format in `wigle-csv.md`.

The Pi is a BLE GATT peripheral; the phone (or the Mac stand-in's client, or
the Android app) is the central. Everything is UTF-8 JSON, one object per
message, messages terminated by `\n`. A message may be split across several
notifications/writes; the receiver appends bytes and splits on `\n`.

- Service UUID: `7a1e0001-5c4e-4d2b-9a8f-3b2a1c0d9e01` (advertised; local name `WarWalker-XXXX`, XXXX = last 4 hex of the BT address)
- `7a1e0002-...` **events** (notify): scanner -> phone
- `7a1e0003-...` **commands** (write, write-without-response): phone -> scanner
- `7a1e0004-...` **info** (read): the `hello` object below, for discovery without subscribing

(All UUIDs share the suffix `-5c4e-4d2b-9a8f-3b2a1c0d9e01`.)

Every event has `"t"` (type) and `"seq"` (monotonic integer per scanner boot +
session; used for replay). Times are Unix epoch milliseconds (`"ts"`).
Coordinates are WGS84 decimal degrees.

Events (scanner -> phone):

```json
{"t":"hello","seq":0,"proto":1,"fw":"0.1.0","model":"pi-zero-2w","bands":["2.4","5","6","ble"],"gps":true,"compass":true,"session":null}
{"t":"wifi","seq":12,"ts":1793975400123,"bssid":"aa:bb:cc:dd:ee:ff","ssid":"Home","auth":"[WPA2-PSK-CCMP][ESS]","freq":5180,"ch":36,"rssi":-67,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0}
{"t":"ble","seq":13,"ts":1793975400200,"mac":"11:22:33:44:55:66","name":"Fitbit","rssi":-80,"mfr":224,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0}
{"t":"status","seq":14,"ts":1793975401000,"bat":78,"charging":false,"gps":{"fix":3,"sats":9,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0,"hdop":0.9,"speed":2.8,"course":312.0},"heading":312.0,"radios":{"2.4":201,"5":148,"6":9,"ble":54},"adapter":true,"rows":1203,"session":"2026-11-06T08-15-02","page":"compass"}
{"t":"mark","seq":15,"ts":1793975402000,"lat":30.27903,"lon":-97.73863}
{"t":"ended","seq":16,"session":"2026-11-06T08-15-02","rows":1203,"file":"WigleWifi_2026-11-06T08-15-02.csv"}
```

- `hello` may add the optional `"sim":true` (never `false`; absent = real
  scan). It means the networks and position are invented: Pi `--simulate`, or
  the Mac stand-in's Simulate walk. Simulated networks use locally administered
  unicast MACs. A phone that sees `sim:true` in any `hello` during a run marks
  the whole run Simulated and never uploads it to WiGLE. It also never counts
  its networks as known, and never sends it to Health or Strava. Details:
  `docs/protocol/NOTES.md`, "Simulated scanners".
- `wifi`/`ble` rows with no GPS fix carry `"lat":null` etc. The phone fills
  in its own location for those rows (and may prefer its own fix when the
  scanner's `acc` is worse). Rows with no location from either side are
  dropped, never uploaded.
- `radios` counts are unique networks seen this session per band.
- `status` is sent every 2 s while connected.

Commands (phone -> scanner):

```json
{"cmd":"start","session":"2026-11-06T08-15-02"}
{"cmd":"stop"}
{"cmd":"replay","from":1180}
{"cmd":"route","name":"Fresh 5k","points":[[30.27,-97.73],[30.28,-97.73]],"turns":[{"lat":30.28,"lon":-97.73,"dir":"right","street":"Elm St"}]}
{"cmd":"streets","scanned":[[[30.27,-97.73],[30.28,-97.73]]],"fresh":[[[30.27,-97.74],[30.28,-97.74]]]}
{"cmd":"stats","dist":3410,"moving":1457,"pace":352,"hr":152,"fresh":0.71,"newNets":38}
{"cmd":"settings","flip":false,"fields":["dist","time","pace","hr","elev","heading","wifi","ble","new","fresh"],"bands":{"2.4":true,"5":true,"6":true,"ble":true}}
{"cmd":"time","ts":1793975400000}
```

- `start` begins a session (the Pi also starts one on its own at boot so a
  walk without the phone still logs; `start` from the phone rolls over to the
  phone's session name).
- The Pi keeps every logged event (wifi/ble/mark/ended) of the session on its
  SD card. `replay {from: N}` resends every logged event with seq > N. After a
  reconnect the phone sends `replay` from just below its **first missing** seq
  (not its highest), and asks again if gaps remain once the replay settles;
  `status` seqs are never logged, so the phone counts a received status as
  present and a never-received one inside the replayed range as filled. The
  Pi pages big replays from its log instead of queueing them all.
  Details and the shared golden fixtures: `docs/protocol/NOTES.md`, `docs/protocol/fixtures/`.
- No line may exceed 64 KB (65,536 bytes before the `\n`); receivers drop longer lines.
- `route`, `streets` and `stats` feed the e-ink Map / Compass / Trip pages.
  `streets` replaces the scanner's street set; a sender with more than fits in
  one line may send the rest in later messages with `"append": true`.
- `stats` is sent by the phone every 5 s during a run. It may add the
  optional `"lat"`, `"lon"` (WGS84 degrees) and `"acc"` (metres): the phone's
  current fix, sent only when the phone has one no older than about 10 s, and
  otherwise left out (never `null`). It is **display-only**: a scanner without
  its own GPS (the lite profile) shows it on the Compass / Map pages while it
  is fresh (15 s); it is never written into logged rows, which keep their null
  fix and are geotagged by the phone. Old scanners ignore the keys. Example:
  `{"cmd":"stats","dist":3410,"moving":1457,"pace":352,"hr":152,"fresh":0.71,"newNets":38,"lat":30.279031,"lon":-97.738632,"acc":4.9}`
- A **lite** scanner (onboard 2.4 GHz Wi-Fi + BLE only, no 6E stick, no GPS)
  says so in `hello`: `"bands":["2.4","ble"]`, `"gps":false`. Phones treat this
  as a normal setup, not a fault: a neutral "Lite scanner · 2.4 GHz + BLE ·
  phone GPS" line, no 5 / 6 GHz gauges (or greyed "not on this scanner"), no
  "adapter missing" / "no GPS fix" warnings, geotag source "Phone".
- The Pi always writes its own WigleWifi CSV per session as a backup.

## WigleWifi CSV (summary)

WigleWifi-1.6, as WiGLE's own Android app writes it (decision, exact header
and example rows: `docs/protocol/wigle-csv.md`): pre-header
`WigleWifi-1.6,appRelease=...,model=...,release=...,device=...,display=...,board=...,brand=...,star=Sol,body=3,subBody=0`,
then `MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,CurrentLongitude,AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type`.
Type is `WIFI` or `BLE`. Frequency (MHz) is what tells 6 GHz channels from
2.4 GHz ones. Quote/escape fields with commas, quotes or newlines. FirstSeen
`yyyy-MM-dd HH:mm:ss` **UTC**. Upload to `https://api.wigle.net/api/v2/file/upload`
(multipart, Basic auth with the user's API Name/Token). Keep the file until
WiGLE accepts it.

