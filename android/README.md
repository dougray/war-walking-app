# WarWalker Android: scanner, routes, training, Strava

Additions from the 2026-11-06 iOS/Pi design (`docs/protocol/ble-v1.md`).
Build and test as before (JDK 17): `./gradlew :app:assembleDebug :app:testDebugUnitTest`.

Tabs: Walk, Routes, Training, Profile, History, Settings.

## Pi scanner (protocol v1)

- `scanner/ScannerProtocol.kt` - UUIDs, newline framing (`LineFramer`, byte-level so split UTF-8 survives), event decoder, command encoder, MTU chunking. Pure Kotlin, tested against every example in the spec.
- `scanner/ScanMerge.kt` - merge rules: band from frequency (2.4 / 5 / 6 GHz / BLE), channel from frequency (WiGLE's rule), position (scanner fix unless missing or the phone's fresh fix is more accurate; rows nobody can place are dropped), dedupe (Wi-Fi: one row per BSSID per 5 s across phone + scanner, compared with `abs` so older replayed rows aren't wrongly dropped; BLE: once per walk), per-band unique counts.
- `scanner/SeqTracker.kt` - `SeqTracker` (port of the iOS one) and `ScannerSession`, the pure session/replay state machine, per `docs/protocol/NOTES.md`: after `start`, rows (and the boot session's `ended`) are ignored until a `status`/`hello` names our session, then the seq set resets; on reconnect `replay {"from": firstGap}` (statuses count as present), a replay settles after 3 statuses, gaps below the first replayed row are asked again, give up after 4 rounds without progress, and once a minute an old gap (5+ behind) is asked for. Every accepted seq goes to a per-walk sidecar (`files/active/<session>.seqs`).
- `scanner/ScannerLink.kt` - BLE central: scan for the service UUID, remember the address (no bonding), 517 MTU request, notifications on `events`, read `info`, serialized writes (queue drained on disconnect so stale chunks never reach the next link), auto-reconnect (`autoConnect=true` after a drop). Writes `time` first after subscribing (the Pi sends 20-byte chunks until the phone's first write), then `settings` (with `units`), then `start` or `replay`. Never sends a line over 64 KB; `LineFramer` drops incoming lines over 65,536 bytes and recovers at the next `\n`.
- `scanner/StreetsBudget.kt` - `streets` goes as ONE message of at most 32 KB (5-decimal coordinates, nearest first, farthest dropped), mirroring iOS.
- Protocol fixtures: `FixtureTest` reads `docs/protocol/fixtures` in place (path passed by Gradle as `warwalker.fixtures`): decodes/round-trips every event and command, reassembles both chunk streams, checks the 64 KB line cap, and runs `replay-gap` and `session-rollover` through `ScannerSession`.
- The walk service merges scanner rows into the same WigleWifi CSV and sends `stats` every 5 s.
- Behavior change: phone rows with no GPS fix are now dropped (previously written as 0,0), per the spec's "rows with no location are never uploaded".

## Reliability (2026-11-10 review fixes)

- **CSV**: WigleWifi-1.6 exactly as `docs/protocol/wigle-csv.md` (`storage/WigleCsv.kt`): pre-header with `star/body/subBody`, `Frequency` (tells 6 GHz from 2.4 GHz), `RCOIs`, `MfgrId` (BLE company id from the phone's scan record or the Pi's `mfr`), BLE rows `Misc [LE]` with empty channel/frequency, FirstSeen in UTC. Walks saved before this keep their 1.4 files; they upload as they are.
- **Wi-Fi scan cadence**: every 30 s (Android allows 4 scans per 2 minutes; the old 10 s gave bursty gaps). With Developer options > "Wi-Fi scan throttling" off (detected on Android 11+), every 10 s. Settings > Scanning says so.
- **Phone geotags**: GPS (2 s) and network (10 s) on separate listeners with `minDistance 0`; `PhoneFixChooser` keeps a GPS fix unless a network fix is >10 s newer and more accurate, and holds it up to 60 s while standing still (so phone rows aren't dropped).
- **Phone BLE with the screen off**: Android 8.1+ pauses unfiltered BLE scans while the screen is off, and an all-empty `ScanFilter` still counts as unfiltered. The walk runs the unfiltered scan plus a second scan with manufacturer-id filters (Apple, Microsoft, Samsung, Google, Garmin, Nordic, TI, Huami, Xiaomi, Espressif; `service/BlePocketScan.kt`), which keeps running in a pocket. Other BLE devices are logged by the phone only with the screen on; the Pi scanner logs all BLE.
- **Precise location required**: with "Approximate" only, Android hides Wi-Fi results, so Start explains and offers the precise prompt / App settings instead of starting a walk that logs nothing.
- **No backups**: `allowBackup=false` plus data-extraction rules excluding everything (cloud and device transfer); walk history is location data. `SecurePrefs` opens the encrypted WiGLE/Strava stores and, if one can't be decrypted (an old restore without its Keystore key), deletes it so the keys are simply asked for again instead of crashing.
- **WiGLE upload**: a 2xx isn't enough: `success:false` or no transaction id (top-level `transid` or `results.transids[].transId`, WiGLE's actual shape) is a failure; the file is kept and WiGLE's message shown. Before retrying a failed walk, the upload log (`/api/v2/file/transactions`) is checked for the same file name, so a timed-out upload that did go through isn't sent twice.
- **Overpass**: replies with a `remark` (runtime error) or no elements are never cached; a remark with no elements is shown as an error, not "no streets".
- **Walk survives a kill**: the service is sticky and the walk is on disk (`service/ActiveWalk.kt`: marker, track sidecar, seq sidecar). A restart (or opening the app) resumes it: the CSV is appended to (never truncated), counts come back from the CSV, the track from its sidecar, and the scanner is asked only for missing seqs. The marker is cleared as soon as the walk is saved, and a walk already in the database is never resurrected (kill during the save). If Android refuses a background foreground-service start, the walk resumes when the app is next opened (within 12 h).

## Routes and city completion (OpenStreetMap only)

- Streets: Overpass API (keyless), `out geom`, walkable ways only (no sidewalks/driveways/private). Cached on disk in `files/osm/` for 30 days in 0.05-degree tiles; one request at a time with a descriptive User-Agent.
- `routes/` is plain Kotlin: `StreetNetwork` (ways split at junctions), `Coverage` (a segment is scanned once a walk passed within 25 m of more than half of it), `RouteFinder` (randomized greedy loop search with a shortest-path return, scoring fresh length minus repeats and distance error), `TurnList`, `Freshness` (fresh for me / fresh for everyone via WiGLE density / stale via WiGLE last-seen).
- WiGLE density: `/api/v2/network/search` per ~250 m cell with the user's key, cached in Room, at most 25 lookups a day (stops for the day on HTTP 429).
- City completion: pick "City here" (`is_in`) or search by name; all walkable ways in the OSM admin area, % of length scanned, scanned/fresh map.
- Map: MapLibre Android 13.7.1 with OpenFreeMap's `dark` style (OSM data, no key, no usage limit; MapLibre caches tiles). Chosen over osmdroid + tile.openstreetmap.org because OSM's own tile servers discourage app traffic, the iOS app uses MapLibre too, and Pocket Nomad already ships the same setup.

## Training (on-device)

`training/Training.kt`: splits (km or mile), moving time, pace, elevation gain, best efforts (1 km, 1 mile, 5 km, 10 km), heart-rate zones (% of max), Banister TRIMP (or an estimate from moving time without HR), CTL/ATL/TSB (42/7-day EWMA), weekly volume, heatmap bins, personal segments (stretches repeated in the same direction on 2+ walks). Heart rate comes from Health Connect (`READ_HEART_RATE`, optional, never affects points). Walks now store a timestamped track (`trackPoints`, Room v4).

## Strava (bring your own API app)

1. strava.com/settings/api: create an app, Authorization Callback Domain `localhost`.
2. Settings > Strava: Client ID + Secret (EncryptedSharedPreferences), Connect.

OAuth: `https://www.strava.com/oauth/mobile/authorize` in a Custom Tab, scope `read,activity:write`, redirect `warwalker://localhost/strava` (Strava white-lists `localhost`), state checked. Token exchange/refresh at `/oauth/token` (refresh token can change; stored each time). Each finished walk uploads as GPX (`/api/v3/uploads`, `data_type=gpx`, `sport_type` Walk/Run/Hike, `external_id`), polled every 2 s; retries on network/5xx/429, refreshes once on 401; duplicates are treated as done. Description starts as "N networks, M new to me · WarWalker" and is updated to "M new to WiGLE" once WiGLE's transaction log shows the upload processed.

## Maps, GPS and WiGLE uploads (2026-11-09)

Screenshots: `docs/screenshots/` (debug-only `DemoActivity`, made-up data).

- **Walk screen**: RADAR | MAP switch (remembered). The map card follows you (OpenFreeMap dark, OSM attribution on): track in radar green, networks as band-coloured dots at their estimated positions (gold ring = new to this phone), clustered to ~10 px cells and capped at 1,500 dots (`map/Targets.kt` `DotDecimator`), nearby OSM streets scanned (green) vs fresh (red), the planned route from Routes with the next turn. Tap for the full-screen map: gestures, recenter, Streets / Signal coverage layers, tap a dot for its target card. Works between walks (the screen listens for a fix while visible). Map data refreshes at most once a second; follow-me uses `moveCamera` when "Remove animations" is on.
- **GPS card**: phone fix (± m, `N 30°16.742' W097°44.318'` or decimal, speed/heading when moving, fix age) and the Pi scanner's fix (2D/3D, sats, ± m), with a GEOTAGGING tag on the device placing rows. Missing permission / approximate only / location services off show a prompt with Allow / App settings / Turn on. Settings > GPS: coordinate format, geotag with Pi scanner (default, the original rule) or phone (`FixResolver.resolve(preferPhone = true)`), battery-optimization hint. No background ("all the time") location is needed: walks run as a foreground service.
- **End-of-walk summary** opens as soon as the walk is saved: map (track + dots, band filter, signal coverage), stats, **WiGLE upload** card with live state (`network/UploadQueue.kt`: uploading -> uploaded + transaction id -> processed "N new to WiGLE" via `WigleFollowUp`, polled every 30 s while open; failed + reason + Retry; "Add your WiGLE key"), Targets and Run log. The same screen is History's walk detail (tap a walk's sketch).
- **History** "WiGLE uploads" card (N uploading / waiting / failed / need key, Upload all now). **Profile** WiGLE account card (user, ranks, GPS totals, this month vs last month, link to wigle.net). **Settings** > WiGLE uploads: Upload on Wi-Fi only (holds back automatic uploads; buttons always send; waiting walks go up when the app opens on Wi-Fi) and Test connection.
- **Targets** (ported idea from Pocket Nomad's HeardRadios): each network's estimated position is the RSSI-weighted centroid of its sightings (weight 10^((rssi+100)/20)); first/last seen, best RSSI, sightings, band, new, open. Searchable list, sort newest / strongest / nearest, filters band / new / open; tap for a map of its sightings coloured by signal plus its signal trend.
- **Signal coverage** (hexagon binning ported from Pocket Nomad `Coverage.kt`, Apache-2.0, `map/SignalCoverage.kt`): where the phone was when rows were logged, 35 m hexagons coloured by the best signal (green >= -65, gold >= -80, red), per band.
- **Run log** (ported from Pocket Nomad `DriveLog.kt`, Apache-2.0, `storage/RunLog.kt`): `files/runlogs/walk-<start>.txt` - start/stop, GPS fix found/lost (30 s), location provider on/off, Pi link changes, saved, upload outcome, app removed from recents, a heartbeat each minute. Never contains locations. View / Share from the walk detail. Walk robustness: the heartbeat also renews the (non-reference-counted) wake lock, so walks no longer lose it after 6 h.
- Per-walk sightings (`files/sightings/walk-<start>.csv`, `map/SightingStore.kt`) keep a saved walk's dots after its WigleWifi CSV is uploaded and deleted. On the phone only.

Needs a real device / key: WiGLE upload + processed results with a real key, Wi-Fi-only detection, GPS speed/heading and accuracy outdoors, Pi scanner fix display and GEOTAG switching, screen-off walks over an hour, map performance with thousands of networks on a mid-range phone.

## Not verified without hardware

Pi scanner BLE link (pairing, MTU, reconnect, replay), the Strava OAuth round trip and upload with a real API app, Health Connect heart-rate reads, and the map rendering on a device were not exercised: no device or scanner was used in this pass.
