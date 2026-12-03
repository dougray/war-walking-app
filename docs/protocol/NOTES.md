# Protocol v1: notes for every implementation

These notes clarify the BLE protocol in
`docs/protocol/ble-v1.md` and come out of
the 2026-11-10 iOS review fixes. They apply to the Pi scanner, the Android app and
the iPhone app. Golden fixtures for the wire format are in `fixtures/` (see its
README). The CSV format is in `wigle-csv.md`.

## Seqs and replay

- The scanner numbers every event of a session `seq` 1, 2, 3, … . `hello` is
  always seq 0. The numbering restarts with each session.
- Logged types are `wifi`, `ble`, `mark` and `ended`. These go in the session's
  event log and can be replayed. `status` takes a seq but is **never logged and
  never replayed**.
- `{"cmd":"replay","from":N}` resends every logged event with **seq > N**, in seq
  order.
- **The phone asks from its first gap, not from its highest seq.** It keeps the
  set of seqs it has processed. Every seq up to some `floor` is present.
  `replay.from` is that `floor`. Asking from the highest seq (the old iOS
  behaviour) could never refill a gap.
- A received `status` counts as present.
- When a replay settles, the phone treats a gap in either of two ways:
  - A gap that lies **inside** the range the replay delivered (above the lowest
    logged seq it brought back) is a status the phone never got. It is marked
    present.
  - A gap **below** the first replayed row means the start of the replay was lost.
    The phone sends `replay` again from the new floor.
- The phone counts a replay as settled when 3 `status` events have arrived after
  it. The scanner sends one every 2 s and queues them behind the replayed events.
- After 4 rounds with no progress, the phone stops asking for those seqs.
- Once a minute, the phone also asks for a replay when a gap is 5 or more seqs
  behind the newest seq and no replay is outstanding. Such a gap is a dropped
  notification.
- **Pi: page big replays.** The phone may ask `replay from 0` for a whole run, which
  can be thousands of events. The Pi must page these from its event log as the
  notification queue drains, never putting them all in the queue at once. With
  `GattLink.MAX_QUEUED_MSGS = 2000` and drop-oldest, a bulk replay loses its own
  start. The in-progress Pi change (`GattLink.replay(log, after, upto)`) does this
  paging. Keep it, and bound `upto` to the session's seq when `replay` arrives.
- A duplicate is harmless: the phone ignores seqs it already has.
- **Resume after iOS closes the app.** The phone saves every seq it accepts to a
  sidecar file, `WarWalker_<session>.seqs`. That file holds one seq per line, plus
  a `#<scanner session>` line whenever the seq space restarts. On relaunch it
  reloads the file, keeps the rows already in its CSV (append mode) and asks
  `replay` from its first gap. It does not re-download the whole run.

## Sessions and rollover

- `start {session}` for a **different** session ends the current one. The scanner
  emits `ended` with the old seq numbering, starts the new session at seq 1, and
  sends a `status` naming the new session right away.
- `start` for the session the scanner is **already on** does nothing, but the
  scanner must still send a `status`, because the phone waits for one before it
  accepts rows. The Pi does this. The Mac stand-in does too, as of 2026-11-10.
- After `start`, the phone ignores rows until a `status` or `hello` names the new
  session. This keeps late rows from the old session from poisoning the seq set.
  If the link drops before that confirmation, the phone throws away the seqs seen
  so far on reconnect and replays from 0.
- If the scanner keeps its own session for 10 s after a `start`, the phone follows
  that session instead and replays it from 0.

## Line size

- Every message is one line of JSON. **No line may be longer than 65,536 bytes**
  (64 KB, not counting the `\n`). Receivers drop longer lines. The iOS
  `LineAssembler` does this always. The Pi `Reassembler` does it only when the
  line spans chunks, so senders must never rely on that.
- `streets`, the only big command:
  - **iOS** sends ONE `streets` message. It keeps the message at 32 KB or less by
    rounding coordinates to 5 decimals (about 1 m) and dropping the farthest
    streets first, since lines are sorted nearest first.
  - `streets` replaces the scanner's whole street set.
  - **Optional extension**, already accepted by the in-progress Pi validator: a
    sender with more lines than fit in one message sends the first part plain,
    then the rest as further `streets` messages with `"append": true`. Each must
    be a complete JSON object.
  - **Android**: either stay at 32 KB or less in one message, which is simplest, or
    use `append`. Never send one line over 64 KB.
- Receivers ignore unknown keys. The `line-at-cap.jsonl` fixture carries a `pad`
  key for this reason.

## Phone position in `stats` (lite scanners)

- `stats` may carry optional `"lat"`, `"lon"` (WGS84 degrees) and `"acc"`
  (metres): the phone's current fix. The Pi's `validate_command` accepts them
  (pi/README.md, "Phone link extensions") and, like every receiver, ignores
  keys it does not know, so old scanners are unaffected.
- **Display-only.** A scanner with no GPS of its own (lite profile) uses it for
  the e-ink Compass / Map pages and route guidance while it is fresh (15 s). It
  is never written into logged rows: those keep `"lat": null` and the phone
  geotags them as usual.
- Senders include it in every `stats` when they have a valid fix no older than
  about 10 s, and otherwise **leave the keys out** (never `null`). `lat` and
  `lon` go together; `acc` only with them. iOS and Android round to 6 decimals
  (about 0.1 m) and `acc` to 0.1 m, so a `stats` line stays well under 1 KB.
  iOS: `StatsCommand.setPosition`; Android: `ScannerCommand.Stats.withPosition`.
- The golden `stats` fixtures have no position; both encoders still match them
  byte-for-value. Unit tests cover encoding with and without a position.
- A lite `hello` has `"bands":["2.4","ble"]` and `"gps":false`. Phones show it
  as a neutral "Lite scanner · 2.4 GHz + BLE · phone GPS" line, hide or grey
  the 5 / 6 GHz bands ("not on this scanner"), skip "Wi-Fi 6E adapter missing"
  and "Scanner GPS: no fix" warnings, and name the phone as the geotag source.
  iOS `ScannerProfile` / Android `ScannerProfile` hold that logic.

## Simulated scanners (`hello.sim`)

- `hello` (the first event and the **info** characteristic) may carry
  `"sim": true`. It is **optional**: absent means a real scan, and senders never
  write `"sim": false`. Receivers treat a missing key, `false` and anything
  that is not JSON `true` as a real scanner. Old receivers ignore the key, as
  they do any unknown key.
- `sim: true` means the run's networks and position are invented: the Pi's
  `--simulate` mode (fake GPS, fake Wi-Fi/BLE) or the Mac stand-in's *Simulate
  walk* mode. The Pi sets it in simulate mode only and never on hardware. The
  Mac stand-in sets it in Simulate walk only, not in Real Wi-Fi scan.
- Invented networks use **locally administered, unicast MACs**: the first octet
  has bit 1 (0x02) set and bit 0 (0x01) clear, for example `x2`, `x6`, `xA`
  and `xE`. They can never be a real vendor (OUI) address, so a leaked row
  cannot pollute anyone's data. Real scans can also contain such MACs
  (randomised BLE addresses, some APs), so a receiver must not use the MAC bit
  to decide whether a run is simulated. Only `hello.sim` decides that.
- **What the phone must do.** If any `hello` during a run says `sim: true`, the
  whole run is simulated. The flag is sticky: a later `hello` without it does
  not clear it. For a simulated run the phone:
  - **never uploads it to WiGLE**, including manual re-uploads from History;
  - never counts its networks as "known" or "new to you", and never counts its
    streets as scanned;
  - never sends the run to Apple Health, Health Connect or Strava;
  - labels it *Simulated* while running, in the summary and in History.
  A local CSV export is fine, since it stays on the device.
- The scanner's own CSV and event log are not marked. Pi simulate mode writes
  to `./sim-data` (not `/var/lib/warwalker`) unless `--data-dir` says otherwise;
  the Mac stand-in writes to its Application Support folder.
- The golden fixtures show the hardware `hello` (no `sim`). `ios/Tests/ProtocolTests.swift`
  covers decoding `sim: true`.

## Text

- JSON is UTF-8. Non-ASCII is sent as raw UTF-8, not as `\u` escapes. The Pi
  uses `ensure_ascii=False`. The Swift `JSONEncoder` also writes raw UTF-8, and
  either form decodes.
- Chunks can split a multi-byte character. Receivers must reassemble the bytes
  before decoding. The fixtures `stream-chunks-20.hex` and `stream-chunks-185.hex`
  include such splits.
- SSIDs can be empty (hidden network), or contain quotes, backslashes, newlines,
  control characters, emoji and combining marks. JSON escaping covers all of
  these. In the CSV they are quoted as described in `wigle-csv.md`.

## Watch (iOS only)

- `startRun` and `stopRun` (watch to phone) carry an `at` time. The phone ignores
  a `startRun` older than 60 s, because `transferUserInfo` can deliver it hours
  late.
- The phone also ignores a `stopRun` sent before its current run started.
- The watch sends `stopRun` for a run it asked the phone to start, even before the
  phone confirms that run.
