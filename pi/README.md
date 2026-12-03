# WarWalker Pi scanner

A Raspberry Pi Zero 2 W that clips to a running vest and does the radio work
the iPhone can't: passive Wi-Fi scans on 2.4 / 5 / 6 GHz, BLE scans, GPS and
compass, a WigleWifi-1.6 CSV per session on the SD card, a 2.13" e-ink
handheld-GPS readout, and a Bluetooth LE link (protocol v1) to the WarWalker
phone app. It works without the phone too: it starts logging at boot.

Passive scanning only: no monitor mode, no deauth, no handshake capture.

![Compass](docs/screens/compass@3x.png) ![Map](docs/screens/map@3x.png)
![Trip](docs/screens/trip@3x.png) ![Satellites](docs/screens/sats@3x.png)

More renders (boot splash, no fix, flipped, menu, calibration, shutdown
summary) are in [`docs/screens/`](docs/screens/); all of them at 3x on one
page: [`docs/screens/contact-sheet.png`](docs/screens/contact-sheet.png).

The pages are the 1-bit cousin of the phone app's Night Radar look ("handheld
GPS meets radar"): a black header with clock, satellites, phone link, page
dots and battery; a compass rose with a radar sweep while logging; a map with
scanned / fresh / route line styles, a heading cone and the networks found in
the last 90 s (open dot = new this run, filled = already seen); a rounded-cell
trip computer; and a sky plot with PRNs plus LED-style band meters. Large
areas stay solid white or black and dither only appears in small, sparse
patches, so the 5 s partial refreshes ghost as little as possible. The boot
splash is followed by a full refresh, so it never ghosts into the first page.

**Already have a pwnagotchi?** It runs this scanner in the **lite** profile
(onboard 2.4 GHz Wi-Fi + BLE, no GPS: the phone geotags every row) on a Pi
Zero W or Zero 2 W with Raspberry Pi OS Lite 32-bit. See
[`bringup/PWNAGOTCHI.md`](bringup/PWNAGOTCHI.md) and "Hardware profiles" below.

## Parts

| Part | Notes |
|---|---|
| Raspberry Pi Zero 2 W | onboard Wi-Fi scans 2.4 GHz on `wlan0`; onboard Bluetooth does BLE scanning **and** the GATT link to the phone |
| Wi-Fi 6E USB adapter, MediaTek **MT7921AU** (`mt7921u` driver) | scans 2.4 / 5 / 6 GHz as `wlan1`; plus a short **micro-USB OTG** adapter/pigtail for the Zero's data port |
| **BN-880** GPS + compass | u-blox M8 GPS on UART (gpsd), QMC5883L or HMC5883L magnetometer on I2C |
| **PiSugar 3** | battery, RTC, one programmable button (tap = MARK, double = page action, long = menu) |
| **Waveshare 2.13" e-Paper V4** (250x122) | mounted portrait, 122x250, SPI |
| 2x 6 mm tactile buttons | prev / next page, to GPIO |

## Wiring

All pin numbers below are **physical header pins** with the BCM GPIO in brackets.

| Signal | Pin | Used by |
|---|---|---|
| 3.3 V | 1, 17 | e-ink VCC (1), BN-880 VCC (17) |
| 5 V | 2, 4 | PiSugar 3 (pogo pins, it feeds the Pi) |
| GND | 6, 9, 20, 25, 30, 34, 39 | everyone |
| SDA / SCL (I2C-1) | 3 / 5 [GPIO2 / 3] | PiSugar 3 (0x57, RTC 0x68) **and** BN-880 compass (0x0D QMC5883L or 0x1E HMC5883L); shared bus, no address clash |
| UART TXD / RXD | 8 / 10 [GPIO14 / 15] | BN-880 GPS: Pi TXD -> GPS RX, Pi RXD <- GPS TX |
| SPI MOSI / SCLK / CE0 | 19 / 23 / 24 [GPIO10 / 11 / 8] | e-ink DIN / CLK / CS |
| e-ink DC | 22 [GPIO25] | e-ink |
| e-ink RST | 11 [GPIO17] | e-ink |
| e-ink BUSY | 18 [GPIO24] | e-ink |
| e-ink PWR | 12 [GPIO18] | e-ink (current Waveshare driver switches panel power on this pin) |
| **Button PREV** | **29 [GPIO5]** -> button -> GND (30) | internal pull-up, active low |
| **Button NEXT** | **31 [GPIO6]** -> button -> GND (34) | internal pull-up, active low |

Why GPIO5 / GPIO6 for the buttons: the e-ink HAT uses GPIO8, 10, 11, 17, 18,
24, 25; the PiSugar 3 uses only 5 V, GND and I2C (GPIO2/3) through its pogo
pins; the GPS uses the UART (GPIO14/15). GPIO5 and 6 are free general-purpose
pins with a ground right next to them (pins 30 and 34), and neither is a boot
strap or an overlay default. Change them with `button_prev_pin` /
`button_next_pin` in the config if the case needs it.

Notes:

- **Power the BN-880 from 3.3 V**, not 5 V: its compass has I2C pull-ups to
  its own VCC and the Pi's I2C pins are 3.3 V only.
- The e-ink HAT covers the whole 40-pin header. In the case stack (e-ink in
  front, Pi, PiSugar behind) either solder the GPS / button wires to the back
  of the header pins before the PiSugar goes on, or skip the HAT's header and
  wire the panel with its 8-pin cable to the pins in the table, which leaves
  the header free.
- The PiSugar 3's own button is read through `pisugar-server`, not a GPIO.
- UART: Bluetooth keeps the PL011, the GPS gets the mini-UART on `/dev/serial0`
  (fine at the BN-880's 9600 baud; `enable_uart=1` fixes the core clock).

## Install on the Pi

**Day one with new hardware: follow [`bringup/README.md`](bringup/README.md)**
(Imager settings, one command per step, parts list, wiring diagram, assembly
order and `warwalker-selftest`). The summary:

1. Flash **Raspberry Pi OS Lite (64-bit, Bookworm)** with Raspberry Pi Imager
   (32-bit also works and is required on a Pi Zero W).
   In its settings set hostname, user, SSH key and your home Wi-Fi (for setup
   and updates over `wlan0`).
2. Boot, SSH in, get this repo onto the Pi (`git clone` or `rsync`), then:

   ```sh
   sudo ./pi/install.sh
   ```

   It installs `iw bluez gpsd i2c-tools python3-venv ...`, turns on I2C / SPI /
   the UART (serial console off) with `raspi-config nonint`, sets the Wi-Fi
   regulatory domain to US (raspi-config, a `cfg80211` module option and
   `iw reg set US`), pins the MT7921AU to `wlan1` with a udev rule and keeps it
   away from NetworkManager, points gpsd at `/dev/serial0`, creates the venv in
   `/opt/warwalker/venv` (with system site packages for gpiozero / lgpio /
   spidev), sparse-clones (Python lib only) Waveshare's
   [e-Paper](https://github.com/waveshareteam/e-Paper) repo to
   `/opt/warwalker/e-Paper` and adds its `RaspberryPi_JetsonNano/python/lib` to
   the venv with a `.pth` file (that is where `waveshare_epd.epd2in13_V4`
   comes from; set `EPAPER_REV=<commit>` to pin it), writes
   `/etc/warwalker/scanner.json` and enables `warwalker-scanner.service`.
3. Install `pisugar-server` with PiSugar's installer (the script prints the
   exact commands; read the script before running it). In its web UI leave the
   custom button actions empty so tap / double / long reach WarWalker.
4. `sudo reboot`, then `journalctl -u warwalker-scanner -f`.

Data lives in `/var/lib/warwalker/`:

- `WigleWifi_<session>.csv` - WigleWifi-1.6 exactly as in
  [`docs/protocol/wigle-csv.md`](../docs/protocol/wigle-csv.md) (adds Frequency,
  so 6 GHz channel 1 is not mistaken for 2.4 GHz channel 1; BLE rows are
  `Misc [LE]` with the company id in MfgrId)
  (rows without a GPS fix are not written; the phone geotags those itself)
- `<session>.events.jsonl` - every wifi / ble / mark / ended event, for `replay`
- `last-run.json` - summary shown on the e-ink after shutdown
- `settings.json`, `ui-state.json`, `compass-cal.json`

`FirstSeen` in the CSV is **UTC**. WiGLE's CSV spec
(<https://api.wigle.net/csvFormat.html>) says FirstSeen is in
`YYYY-MM-DD hh:mm:ss` format and "assumes UTC". Local time
(America/Chicago) would put every row 5-6 hours off on WiGLE. Session
*names* stay in local time.

## How it stays up

- **wlan1 is brought up by the scanner.** `install.sh` keeps the MT7921AU
  away from NetworkManager, so nothing else ever sets it UP. The unit runs
  `ip link set wlan1 up` before start, and the scan loop does the same
  whenever `iw` says `Network is down (-100)`, for example after a re-plug.
- **Runs as root, deliberately** (see the comment in
  `systemd/warwalker-scanner.service`). It needs CAP_NET_ADMIN (iw, ip),
  CAP_SYS_TIME (the clock), BlueZ's GATT/advertising managers on the system bus,
  SPI/GPIO/I2C devices and `systemctl poweroff`. The unit adds
  `NoNewPrivileges`, `PrivateTmp` and `ProtectHome=read-only`.
- **Every task is supervised.** Wi-Fi, BLE, GPS, PiSugar, buttons, display,
  clock and GATT each run under `App._supervise`. A crash is logged with its
  traceback and the task starts again with backoff (1 s, doubling to 60 s).
  `journalctl -u warwalker-scanner | grep crashed` lists them.
- **GATT survives bluetoothd.** The server waits for its controller's Adapter1
  (normally `hci0`; see "Bluetooth controller"), retries
  RegisterApplication / RegisterAdvertisement with backoff, and registers again
  when bluetoothd restarts (NameOwnerChanged) or the adapter comes back
  (InterfacesAdded). When the phone disconnects (Device1 `Connected=false`)
  the subscription is reset even if BlueZ never calls StopNotify, and the
  advertisement is registered again so advertising always resumes.
- **Advertisement**: the 128-bit service UUID plus LocalName. Flags + UUID
  take 21 of the 31 bytes, so BlueZ moves the name to the scan response. If
  the controller or BlueZ rejects that, the server falls back to a UUID-only
  advert. The phone matches on the UUID, so both work.
- **The ObjectManager at the app root** is provided by dbus-next, which
  answers GetManagedObjects for any path with the objects below it. A test
  checks this.
- **Replay never floods memory.** `replay` becomes a range of the session's
  `.events.jsonl` that the GATT pump pages in, 100 events at a time, whenever
  fewer than 20 messages are queued. While a range is pending, new logged
  events join it instead of jumping ahead, so seqs always arrive in order. If
  the phone drains slower than we scan, logged events are deferred to the log
  the same way. Only `status` messages are ever dropped.
- **Clock**: NTP, then GPS, then the PiSugar RTC. At boot the RTC is applied
  only if it holds a sane time (after 2026-11-01) and NTP has not synced.
  An unset PiSugar reads 2000 and is ignored. With a GPS fix and no NTP, the
  clock is set from GPS when it is more than 5 s off, and written back to the
  RTC. The phone's `time` command does the same unless NTP is synced. Event
  and CSV timestamps use GPS time while the system clock is still wrong, so a
  row, which always has a fix, is never dated 1970 or 2000. A boot session
  started before the clock was right is called `unsynced-xxxxxx` and is
  renamed to its real start time (files included) once the clock is set.
- **E-ink pushes run in a worker thread.** The Waveshare driver busy-waits up to
  about 2 s on BUSY, which would block scans and the phone link. One push at a time
  (a lock), and the shutdown summary waits for a push still in flight.

## Hardware profiles, battery boards, e-ink revisions

All in `/etc/warwalker/scanner.json`; the journal's first lines say what was
picked (`journalctl -u warwalker-scanner | grep profile`).

- **`"profile"`**: `"full"` (6E stick on `wlan1` + BN-880 GPS/compass),
  `"lite"` (onboard radios only: `wlan0` 2.4 GHz scanned in managed mode
  while it stays your home connection, onboard BLE, no GPS, no compass) or
  `"auto"` (full if the MT7921AU stick or a compass is present at start, else
  lite). `install.sh --profile lite|full` writes it. In lite, `hello.bands` is
  `["2.4","ble"]`, `hello.gps` / `hello.compass` are false, `status.gps` has
  no fix, every `wifi` / `ble` row goes out with `"lat": null` and the phone
  geotags it (spec, rows with no fix). The Pi's CSV only takes rows with a
  fix, so it stays empty in lite. `hello.model` comes from
  `/proc/device-tree/model`: `pi-zero-2w`, `pi-zero-w`, ...
- **`"low_power"`**: `"auto"` (default) slows down on a single-core CPU
  (Pi Zero W): e-ink at most every 10 s, Wi-Fi scans at most every 2 s.
  `"on"` / `"off"` force it.
- **`"battery"`**: `"auto"` (default), `"pisugar"`, `"upslite"` or `"none"`.
  Auto: pisugar-server installed or answering, or a PiSugar on I2C (PiSugar 3
  at 0x57, PiSugar 2 at 0x75) → PiSugar; a fuel gauge at 0x36 → UPS-Lite
  (MAX17040 / MAX17048 read with smbus2: VCELL reg 0x02, SOC reg 0x04;
  charging from GPIO4, `"upslite_charge_pin"`); else none, and the header
  hides the battery icon. Only a PiSugar has an RTC and a button.
- **`"epd_model"`**: `"auto"` (default), `"V2"`, `"V3"` or `"V4"`. The 2.13"
  panel came in three revisions with different drivers. `warwalker-selftest`
  draws a labelled page with each and saves your pick to
  `/etc/warwalker/epd-model`, which `auto` uses (V4 if nothing was picked).
  V2's driver needs `init(PART_UPDATE)` before partial refreshes; V3 / V4 do
  that inside `displayPartial` (see `display.py`). By hand:
  `sudo /opt/warwalker/venv/bin/python -m warwalker_scanner.display --test V3`
  then `--save V3`.

32-bit Raspberry Pi OS (armhf, needed on a Zero W) is supported: `install.sh`
takes Pillow from apt (`python3-pil`) and the other wheels from piwheels.org
(armv6l / armv7l builds).

Security updates: `install.sh` turns on `unattended-upgrades` for the Debian
security suite (64-bit), the Raspbian archive (32-bit) and the Raspberry Pi
archive. That is what keeps Pillow patched on the Pi: Debian backports the
fixes into its 9.4 package, so a scanner that `osv-scanner` would flag by
version number is still patched. It never reboots on its own. CI checks
`requirements-test.txt`, which pins a current Pillow.

## Bluetooth controller

The MT7921AU stick (NETGEAR A8000, ALFA AWUS036AXM) is a Wi-Fi + Bluetooth combo
chip. `btusb` registers its Bluetooth as a second controller, and whichever
registers first becomes `hci0`, so the stick's can end up as `hci0`. The scanner
therefore does not assume `hci0`:

- `"bt_adapter": "auto"` (the default in `/etc/warwalker/scanner.json`) picks
  the lowest-numbered controller that is **not on USB**. That is the Zero 2 W's
  onboard one on the UART (`/sys/class/bluetooth/hciN/device/subsystem` is
  `serial`; SDIO on other boards also counts as onboard). If only USB
  controllers exist at start-up, it waits up to 20 s for the onboard one, then
  falls back to the lowest-numbered controller, then to `hci0`. A kernel
  `hciattach` setup (parent `tty`) also counts as onboard.
- `"bt_adapter": "hci1"` names one, always. The old key `ble_adapter` still
  works.
- The same controller runs the GATT link + advertising **and** BLE scanning.
  The stick's Bluetooth stays idle: it shares its radio with the Wi-Fi that
  scans 5/6 GHz, so scanning BLE on it could cost Wi-Fi scan time.
- The journal says which one it chose:
  `journalctl -u warwalker-scanner | grep 'Bluetooth controller'`.
  `sudo warwalker-selftest` lists the controllers it finds and which one the
  scanner uses. By hand:
  `/opt/warwalker/venv/bin/python -m warwalker_scanner.btadapter`.

**Optional: switch the stick's Bluetooth off.** The scanner works without this,
and `install.sh` does not do it. The stick's Wi-Fi uses `mt7921u`, not
`btusb`, so blocking `btusb` leaves Wi-Fi alone. It also blocks any other USB
Bluetooth dongle, but the Zero 2 W's onboard Bluetooth is on the UART and is
not affected.

```sh
echo 'blacklist btusb' | sudo tee /etc/modprobe.d/warwalker-no-usb-bt.conf && sudo reboot
```

Undo it with `sudo rm /etc/modprobe.d/warwalker-no-usb-bt.conf && sudo reboot`.

## E-ink driver

`epdconfig.py` (Waveshare's e-Paper repo, current `master`) chooses its GPIO
backend at import time. It uses `RaspberryPi` (gpiozero + spidev) if
`/proc/cpuinfo` contains "Raspberry", `SunriseX3` if
`/sys/bus/platform/drivers/gpio-x3` exists, and `JetsonNano` otherwise. Older
revisions checked `/sys/bus/platform/drivers/gpiomem-bcm2835` instead, which
newer Raspberry Pi kernels no longer provide under that name, so they could pick JetsonNano on a Pi. `install.sh` now
checks which backend the driver chose, not just that it imports.

If it reports anything but `RaspberryPi`:

```sh
cd /opt/warwalker/e-Paper && sudo git fetch --depth 50 origin master && sudo git checkout -q FETCH_HEAD   # current master
grep -n 'Raspberry' RaspberryPi_JetsonNano/python/lib/waveshare_epd/epdconfig.py                         # the check it uses
```

Last resort: in `epdconfig.py`, change the detection line to
`implementation = RaspberryPi()`. The scanner runs headless (logs a warning)
until the panel works.

## Phone link extensions

- `stats` accepts optional `"lat"`, `"lon"` (and `"acc"`, metres): the phone's
  current position. A scanner without GPS (lite) shows it on the Compass and
  Map pages and uses it for route guidance, while it is fresh (15 s, like the
  rest of `stats`). It is never written into logged rows: those keep their
  null fix and the phone geotags them itself. Phones that do not send it get
  the `PHONE GPS` placeholders. Scanners that ignore it are unaffected.

- `streets` accepts an optional `"append": true`. Without it, the street lines
  replace what the scanner has. With it, they are added. A phone with more
  street geometry than fits in one message (the Pi drops any single message
  over 64 KB without a newline) sends the first part plain and the rest as
  appends. Each message is still one complete JSON object. The scanner keeps
  at most 4,000 lines of each kind.

## Using it

- **Buttons**: PREV / NEXT cycle Compass -> Map -> Trip -> Satellites (the last
  page is remembered). PiSugar **tap** = MARK (a `mark` event at your
  position), **double** = map zoom (on the Map page), **long** = menu (Flip
  screen, Calibrate, End/New session, Shut down, Close; PREV/NEXT move, tap
  chooses, long closes).
- About 150 m before a route turn the screen jumps to the Map and goes back to
  your page once the turn is passed.
- **Compass calibration**: menu -> Calibrate, then turn the scanner through a
  slow figure-8 for 20 s. Offsets are saved to `compass-cal.json`. Until it is
  calibrated, or with no compass, the heading comes from the GPS course while
  you move (>= 1 m/s). Set `compass_declination` for your area (Austin: 2.5)
  and `compass_mount_offset` if the module is not mounted facing forward.
- **Shut down** from the menu (or `sudo poweroff`): the session is closed, the
  CSV flushed, and the e-ink keeps the last run's summary with no power.

## Phone link (protocol v1)

GATT service `7a1e0001-5c4e-4d2b-9a8f-3b2a1c0d9e01`, advertised as
`WarWalker-XXXX` (last 4 hex digits of the BT address): events (notify)
`...0002`, commands (write / write-without-response) `...0003`, info (read,
the `hello` object) `...0004`. Newline-delimited JSON, chunked to the ATT MTU
(20-byte chunks until the phone's first write tells BlueZ's MTU, then MTU-3).
`hello` is sent on subscribe; `status` every 2 s; `replay {"from": N}`
resends every logged event with `seq > N`. See the spec in
`docs/protocol/ble-v1.md`.

## Develop / test on a Mac (no Pi needed)

```sh
python3 -m venv /tmp/ww-pi-venv
/tmp/ww-pi-venv/bin/pip install Pillow pytest dbus-next   # dbus-next only to test the D-Bus classes
cd pi
/tmp/ww-pi-venv/bin/python -m pytest -q                    # all tests
/tmp/ww-pi-venv/bin/python -m warwalker_scanner.render --demo out/ --scale 3
/tmp/ww-pi-venv/bin/python -m warwalker_scanner --simulate --duration 30
```

`--simulate` walks a 1.6 km loop around 30.2672, -97.7431 through ~320 fake
access points (2.4 / 5 / 6 GHz, hidden SSIDs, awkward names) and 120 BLE
devices. The fake `iw` prints real `iw dev ... scan` text so the parser runs
exactly as on the Pi; GPS, compass, battery and buttons are fakes; a fake
phone sends `route`, `streets` and `stats`; the GATT link is replaced by a
loopback. Output goes to `./sim-data/`: the CSV, the event log, and the e-ink
pages as PNG in `sim-data/screens/` (`latest.png` plus one per page, and
`shutdown.png`). Options: `--speedup N` (walk faster, default 6),
`--no-phone`, `--data-dir`, `-v`, `--profile lite` (a reflashed pwnagotchi:
`wlan0` only, no GPS / compass / battery; the fake phone sends its position in
`stats`), `--low-power` (single-core pacing).

Install check without a Pi: `install.sh` has a dry-run mode for a Bookworm
arm64 container (on Apple Silicon `docker run --platform linux/arm64
debian:bookworm`, with `non-free-firmware` enabled and the
`archive.raspberrypi.com` bookworm repo added). `sudo WARWALKER_DRYRUN=1
./install.sh` installs the packages, venv, Waveshare driver, config, udev rule
and unit for real and only prints the `raspi-config` / `iw` / `rfkill` /
`systemctl` steps. Then `/opt/warwalker/venv/bin/pytest` from `pi/`,
`systemd-analyze verify /etc/systemd/system/warwalker-scanner.service` and
`warwalker-selftest --quick` (every hardware check FAILs with its fix). The
Waveshare check is expected to fail there (no "Raspberry" in `/proc/cpuinfo`).
Never set `WARWALKER_DRYRUN` on the Pi.

Code map (`warwalker_scanner/`): `wifi` (iw runner + parser), `ble` (bleak),
`gatt` (protocol link + BlueZ D-Bus peripheral via dbus-next), `protocol`,
`gps` (gpsd), `compass` (QMC5883L / HMC5883L, calibration, heading fallback),
`pisugar`, `clock` (NTP / GPS / RTC policy), `buttons`, `session` + `csvlog`, `nav` (route + page logic),
`pages` (pure-PIL renderer) + `icons` (1-bit icon set) + `render` (demo CLI + contact sheet), `display` (Waveshare / PNG,
refresh policy), `app` (asyncio wiring), `sim` (fakes), `config`.

Fonts (bundled in `warwalker_scanner/fonts/`, see `fonts/LICENSES`): Spleen
2.2.0 bitmap fonts (BSD 2-Clause, `LICENSE_SPLEEN`) at their native 6x12 /
8x16 / 5x8 strikes for all small text, and DejaVu Sans Condensed Bold
(Bitstream Vera / DejaVu license, `LICENSE_DEJAVU`) for the big numbers, all
drawn without anti-aliasing. Icons are hand-drawn pixel art in `icons.py`.

Grayscale: Waveshare's `epd2in13_V4` driver only offers black/white (full,
fast and partial refresh); it has no 4-gray mode, so the pages are strictly
1-bit.
