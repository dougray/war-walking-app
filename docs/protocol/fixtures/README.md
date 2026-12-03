# Protocol golden fixtures

These are the wire bytes of protocol v1. The Pi reference implementation
(`pi/warwalker_scanner`) wrote them. Every implementation (Pi, Android, iPhone)
should decode them and reassemble them in its tests. Rules: `../NOTES.md`.

Regenerate from the repo root with the Pi's virtualenv:

```sh
python docs/protocol/fixtures/generate.py
```

Time is frozen, so a regeneration changes bytes only when the Pi's encoder or
event shapes change. If that happens, review the diff: it is a protocol change.

| File | What it holds | A receiver must… |
|---|---|---|
| `events.jsonl` | One of every event type, from a real `Session` and `App`. It covers `hello`, Wi-Fi rows on 2.4, 5 and 6 GHz, and a 6 GHz channel 1 row (5955 MHz, the same channel number as 2.4 GHz ch 1). It also has rows with a hidden (empty) SSID, a Unicode SSID (`Café ☕ 東京 🛜`), an escaped SSID (quote, comma, backslash, newline, tab, U+0001), a combining-mark SSID, and a null GPS fix. The BLE rows include one with manufacturer id 76, one with no name and `mfr: null`, and one with a null fix. Then come `mark`, a `status` with a fix and one without, the `ended` that a session rollover sends, and an unknown future type `{"t":"future","seq":99}`. | decode every line, keep the unknown type's seq, and round-trip the known types to the same JSON values |
| `commands.jsonl` | Every command: `start`, `stop`, `replay` 0 and N, `route` (with non-ASCII in the name), `streets`, `stats` (full, and with null pace/hr/fresh), `settings` (with `units`), `time`. Each one passes the Pi's `validate_command`. | decode every line and round-trip it to the same JSON values |
| `stream.jsonl` | `events.jsonl` with a padded unknown event in front, so the chunk boundaries below fall inside multi-byte UTF-8 characters. | n/a (source of the chunk files) |
| `stream-chunks-20.hex`, `stream-chunks-185.hex` | `stream.jsonl` cut by `protocol.chunk` at 20 bytes (ATT MTU 23) and 185 bytes (MTU 188). One chunk per line, in hex. Some boundaries fall inside UTF-8 sequences (the generator asserts this). | feed the chunks in order and get back exactly the lines of `stream.jsonl`, with nothing left in the buffer |
| `line-at-cap.jsonl` | One `streets` line of exactly 65,536 bytes before the `\n`, the largest line allowed. It has an extra `pad` key that receivers ignore. | accept and decode it |
| `line-over-cap.jsonl` | The same at 65,537 bytes. Senders must never send this. | drop it, then keep working: the next line must still come through |
| `replay-gap.jsonl` | A scripted link drop, from the Pi's real seq numbering and replay. Each line is `{"dir":"scanner"\|"phone"\|"note","msg":…}`. The phone holds seq 1–4. Seq 5–10 are produced while the link is down, and seq 7 is a status that is never logged. The phone sends `replay {"from":4}`, its first gap, and the Pi resends 5, 6, 8, 9 and 10. Live statuses follow. | end with every seq 1–14 present. Seq 7 is counted present once the replay settles, after 3 statuses. No second replay is needed. |
| `session-rollover.jsonl` | The scanner is on its boot session. The phone sends `time` and `start`. The scanner emits `ended` for the boot session (old numbering), then a `status` naming the phone's session with seq 1, then new rows. Next the phone re-sends `start` for the same session: the scanner does not roll over, and confirms with a `status`. Finally the phone sends `stop` and gets `ended`. | ignore rows until the confirming `status`, then reset its seq set |

The iOS tests are in `ios/Tests/FixtureTests.swift`, which reads these files in
place.
