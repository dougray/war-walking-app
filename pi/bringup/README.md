# WarWalker scanner: day-one bring-up

Everything to go from a bag of parts to a scanner that logs, in order. Each
step you run is **one command, copy-paste**; the only GUI step is Raspberry Pi
Imager.

| File | What |
|---|---|
| [PARTS.md](PARTS.md) | What to buy, typical prices (Nov 2026), about $257-285 all in (CanaKit Pi kit + NETGEAR A8000; stock checked 11-10) |
| [WIRING.md](WIRING.md) + [wiring.png](wiring.png) | Every pin, matching the code and the case |
| [ASSEMBLY.md](ASSEMBLY.md) | Order of operations: fit coupon, bench test, then the case |
| [selftest.sh](selftest.sh) | On the Pi: PASS / FAIL for every subsystem, with the fix; picks the e-ink model (V2 / V3 / V4) |
| [PWNAGOTCHI.md](PWNAGOTCHI.md) | **No parts yet?** Reflash a pwnagotchi (Pi Zero W / Zero 2 W + 2.13" e-ink) into a lite scanner: 2.4 GHz + BLE, the phone supplies the position |
| `make_wiring.py` | Redraws `wiring.png` |

Placeholders below: `<user>` is the user name you pick in Imager. The Pi is
reached as `warwalker.local` (mDNS; works from a Mac on the same Wi-Fi).

## 1. Flash the SD card (Raspberry Pi Imager, the one GUI step)

1. Open **Raspberry Pi Imager** (install it on the Mac with `brew install --cask raspberry-pi-imager`).
2. **Device**: Raspberry Pi Zero 2 W.
3. **OS**: Raspberry Pi OS (other) → **Raspberry Pi OS (Legacy) Lite (64-bit)**,
   the Bookworm release. `install.sh` targets Bookworm; the newer Trixie Lite
   will probably work but has not been tried.
4. **Storage**: the 32 GB microSD.
5. **Next → Edit settings** (OS customisation):
   - **General**
     - Hostname: `warwalker`
     - Username / password: your choice (this is `<user>`)
     - Configure wireless LAN: your home Wi-Fi SSID + password, **Wireless LAN country: US**
     - Locale: time zone **America/Chicago**, keyboard layout **us**
   - **Services**
     - Enable SSH → **Allow public-key authentication only**
     - Paste your Mac's public key. To copy it first, in Terminal:
       `pbcopy < ~/.ssh/id_ed25519.pub` (use your key's file name if different)
   - **Options**: leave telemetry off.
6. **Save → Yes** to apply the settings → **Yes** to erase. Put the card in the Pi.

## 2. First boot

Put the card in, connect power (the PiSugar's USB-C, or the Pi's PWR port while
on the bench). The first boot takes 2-3 minutes (it resizes the file system and
joins your Wi-Fi). This command waits until it answers:

```sh
until ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new <user>@warwalker.local true; do sleep 5; done; echo "Pi is up"
```

## 3. Copy the code over (from the repo root on the Mac)

```sh
scp -r pi <user>@warwalker.local:~/warwalker-pi
```

## 4. Install (one command, about 10-15 minutes on a Zero 2 W)

```sh
ssh -t <user>@warwalker.local 'sudo ~/warwalker-pi/install.sh'
```

It installs packages, turns on I2C / SPI / UART, sets the Wi-Fi region to US,
pins the MT7921AU to `wlan1`, sets up gpsd, the Python venv, the Waveshare
driver (and checks it picked the Raspberry Pi GPIO backend), and installs
`warwalker-selftest`. Safe to run again.

## 5. PiSugar power manager (vendor script; read it, then run it)

```sh
ssh -t <user>@warwalker.local 'curl -fsSL https://cdn.pisugar.com/release/pisugar-power-manager.sh -o /tmp/pisugar.sh && less /tmp/pisugar.sh && sudo bash /tmp/pisugar.sh -c release'
```

Pick **PiSugar 3** when it asks. Its web UI (`http://warwalker.local:8421`)
must have **no** custom button actions, so single / double / long reach the
scanner (that is the default).

## 6. Reboot

```sh
ssh <user>@warwalker.local 'sudo reboot'
```

## 7. Self test

```sh
ssh -t <user>@warwalker.local 'sudo warwalker-selftest'
```

It checks the Wi-Fi 6E stick (`0e8d:7961` or the NETGEAR A8000's `0846:9060`, driver `mt7921u`), that `wlan1`
comes up and scans 2.4 / 5 / 6 GHz, region US, Bluetooth + the scanner's
advertisement, gpsd fix and satellites, the compass on I2C, PiSugar server +
battery + RTC, the clock, an e-ink test pattern, and asks you to press PREV,
NEXT and the middle button. Every FAIL prints the fix. `--quick` skips the
parts that need you.

Do the GPS part **outdoors**: the first fix after power-up takes 1-5 minutes.

## 8. Watch it run

```sh
ssh -t <user>@warwalker.local 'journalctl -u warwalker-scanner -f'
```

Then on the phone: WarWalker app → Scanner → it finds `WarWalker-XXXX`.

## Updating later

The `rm` matters: `scp -r` into an existing folder nests the copy as
`~/warwalker-pi/pi` and the old code gets installed again.

```sh
ssh <user>@warwalker.local 'rm -rf ~/warwalker-pi' && scp -r pi <user>@warwalker.local:~/warwalker-pi && ssh -t <user>@warwalker.local 'sudo ~/warwalker-pi/install.sh && sudo systemctl restart warwalker-scanner'
```

## Getting the CSVs off

```sh
scp '<user>@warwalker.local:/var/lib/warwalker/WigleWifi_*.csv' ~/Downloads/
```
