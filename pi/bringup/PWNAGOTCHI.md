# Turn a pwnagotchi into a WarWalker scanner

A pwnagotchi is already most of a WarWalker scanner: a Pi Zero W or Zero 2 W,
a Waveshare 2.13" e-ink in a clip-on case, and often a battery board. Reflash
it and it runs the scanner in the **lite** profile until the full parts
(Wi-Fi 6E stick, GPS) arrive.

What lite does and doesn't do:

| | Full scanner | Lite (this page) |
|---|---|---|
| Wi-Fi | 2.4 / 5 / 6 GHz on the 6E stick + 2.4 on `wlan0` | 2.4 GHz on the onboard `wlan0` |
| BLE scan + phone link | onboard Bluetooth | same |
| Position | BN-880 GPS | **the phone's**: rows go to the phone with no fix and it geotags them |
| Compass | yes | no (`NO HDG`); the e-ink starts on the Trip page |
| Pi's own CSV | rows with a fix | stays empty (no GPS); the phone's run is the record |
| Battery | PiSugar 3 | PiSugar 2 / 3, UPS-Lite, or none (found automatically) |

So **keep the phone connected while you walk**: without it, lite logs
networks with no position at all, and those never go to WiGLE.

Monitor mode is gone after the reflash (pwnagotchi's patched nexmon Wi-Fi
firmware is replaced by the stock one). WarWalker never needs it: it uses
ordinary `iw` scans and BLE scans, and never captures handshakes or deauths.

You need: the pwnagotchi, its microSD card, a microSD reader for the Mac, and
a USB cable. One command per step; the only GUI step is Raspberry Pi Imager.

## 1. Optional: back up the pwnagotchi first

The card holds the pwnagotchi's captured handshakes and its trained AI
"brain". Reflashing erases both. Pick **one** of these, or skip this step if
you don't want them.

### Option A: full image of the card (everything, restorable as-is)

Takes as much free space on the Mac as the card's size (for example 32 GB)
and 10-30 minutes. Take the card out of the pwnagotchi and put it in the
Mac's reader. Find its disk number (look for the card's size, *external,
physical*, usually with a `boot` partition):

```sh
diskutil list external
```

> **Check the disk number three times.** In the next two commands `N` must be
> the SD card's number from the list above, for example `/dev/disk4` means
> `N` = 4. Reading the card does not change it, but the wrong number in the
> wrong place of a `dd` command can erase a disk. If in doubt, stop and ask.

Unmount it (replace `N`):

```sh
diskutil unmountDisk /dev/diskN
```

Copy it to the Desktop (replace `N`; asks for your Mac password; Ctrl-T shows
progress too):

```sh
sudo dd if=/dev/rdiskN of="$HOME/Desktop/pwnagotchi-backup.img" bs=4m status=progress
```

To restore it later, write the `.img` back with Raspberry Pi Imager
(*Use custom*).

### Option B: copy just the handshakes and brain over USB

Only if you know the pwnagotchi's SSH password (often still the image's
default). Plug a USB cable into the pwnagotchi's **data** port (the inner one,
marked USB, not PWR) and the Mac, wait about 2 minutes for it to boot. It
shows up as a new USB network adapter on the Mac (often named *RNDIS/Ethernet
Gadget* or *USB 10/100 LAN*) with the pwnagotchi at `10.0.0.2`. Find its
name; it is the port that appears when you plug the cable in:

```sh
networksetup -listallhardwareports | grep 'Hardware Port'
```

Give the Mac the address next to it (put that port's name in the quotes; do
not pick Wi-Fi or your normal Ethernet):

```sh
sudo networksetup -setmanual "RNDIS/Ethernet Gadget" 10.0.0.1 255.255.255.0
```

Then copy (it asks for the pwnagotchi's password; the user is usually `pi`):

```sh
ssh pi@10.0.0.2 'sudo tar czf - /root/handshakes /root/brain.nn /root/brain.json /root/peers /etc/pwnagotchi 2>/dev/null' > "$HOME/Desktop/pwnagotchi-files.tgz"; ls -lh "$HOME/Desktop/pwnagotchi-files.tgz"
```

A few hundred KB or more means it worked. Missing files are skipped (newer
images keep fewer of them). A tiny file plus a sudo password error means this
image's user has no password-free sudo: use option A instead.

## 2. Flash Raspberry Pi OS Lite 32-bit (Raspberry Pi Imager)

1. Card in the Mac. Open **Raspberry Pi Imager**
   (`brew install --cask raspberry-pi-imager` if it is not installed).
2. **Device**: **Raspberry Pi Zero** if the board says *Zero W*, or
   **Raspberry Pi Zero 2 W** if it says *Zero 2 W*. Not sure? Pick
   Raspberry Pi Zero: the 32-bit image below runs on both.
3. **OS**: Raspberry Pi OS (other) → **Raspberry Pi OS (Legacy) Lite
   (32-bit)**, the **Bookworm** release. 32-bit is required for a Zero W
   (its ARMv6 CPU cannot run 64-bit).
4. **Storage**: the pwnagotchi's card.
5. **Next → Edit settings**:
   - **General**: Hostname `warwalker`; username / password your choice (this
     is `<user>` below); Configure wireless LAN: your home Wi-Fi, **Wireless
     LAN country: US**; Locale: **America/Chicago**, keyboard **us**.
   - **Services**: Enable SSH → **Allow public-key authentication only**,
     paste your Mac's key (copy it first with `pbcopy < ~/.ssh/id_ed25519.pub`).
   - **Options**: telemetry off.
6. **Save → Yes → Yes** (erases the card). Put it back in the pwnagotchi.

## 3. First boot

Power it from the **PWR** port (or its battery board). The first boot takes
3-5 minutes on a Zero W. This waits until it answers:

```sh
until ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new <user>@warwalker.local true; do sleep 5; done; echo "Pi is up"
```

If the Mac already knew a `warwalker.local` key, clear it first with
`ssh-keygen -R warwalker.local`.

## 4. Copy the code over (from the repo root on the Mac)

```sh
ssh <user>@warwalker.local 'rm -rf ~/warwalker-pi' && scp -r pi <user>@warwalker.local:~/warwalker-pi
```

## 5. Install with the lite profile

About 20-40 minutes on a Zero W (single core; packages come prebuilt from
piwheels.org), 10-15 on a Zero 2 W:

```sh
ssh -t <user>@warwalker.local 'sudo ~/warwalker-pi/install.sh --profile lite'
```

`--profile lite` skips the GPS (gpsd, UART) and the 6E stick setup and writes
`"profile": "lite"` and `"wifi_ifaces": {"wlan0": ["2.4"]}` to
`/etc/warwalker/scanner.json`. Leaving it out (`auto`) also works: the scanner
then picks lite at every start because it finds no 6E stick and no compass.
Once the full parts are fitted, run the installer again with `--profile full`.

Battery: a **UPS-Lite** needs nothing else. A **PiSugar 2 or 3** needs
pisugar-server, step 5 of [README.md](README.md). No battery board is fine
too (the e-ink header then hides the battery icon).

## 6. Reboot

```sh
ssh <user>@warwalker.local 'sudo reboot'
```

## 7. Self test and pick the e-ink model

```sh
ssh -t <user>@warwalker.local 'sudo warwalker-selftest'
```

It shows the board (Zero W or Zero 2 W), the profile (lite), which battery
board it found and the reading, scans `wlan0` (and checks home Wi-Fi is still
connected afterwards), checks Bluetooth, then the **e-ink picker**: Waveshare
sold this 2.13" panel as V2, V3 and V4, each with its own driver, and the
label is usually hidden under the case. The selftest draws a test page with
each driver in turn; the right one shows a clean page with a big **V2**,
**V3** or **V4** on it. Type that number (`2`, `3` or `4`) when it asks
*Which one looks right?*. It is saved to `/etc/warwalker/epd-model` and the
scanner uses it from then on (`"epd_model": "auto"`). A wrong driver shows
nothing, noise or a shifted page; that is expected.

GPS, compass and 6E stick show as `INFO ... not fitted (lite)`. If it asks you
to press PREV / NEXT and there are no such buttons, let it time out.

If the pages are upside down in the case, use the phone app's e-ink settings
(*Flip*), or set `"flip": true` in `/etc/warwalker/scanner.json`.

## 8. Pair from the phone

```sh
ssh -t <user>@warwalker.local 'sudo systemctl restart warwalker-scanner && journalctl -u warwalker-scanner -f'
```

The journal shows the board, `profile lite`, the battery backend and
`e-ink: Waveshare 2.13in V3` (or whichever). Then on the phone: WarWalker app
→ Scanner → `WarWalker-XXXX`. It reports bands 2.4 GHz + BLE only, so the app
does not expect 5 / 6 GHz. (The Android app's status line says
"Wi-Fi 6E adapter missing" on a lite scanner; that is accurate, not a fault.)

## Notes

- **Home Wi-Fi stays up.** At home `wlan0` is both the scanner and your
  connection. `iw scan` in managed mode leaves the connection in place (the
  radio hops channels for a moment between data); lite scans at most every
  2 s for that reason. While you walk, NetworkManager keeps looking for home
  and the scans carry on.
- **Zero W (single core)**: the scanner notices one CPU and slows itself down:
  e-ink refresh every 10 s instead of 5, Wi-Fi scans at most every 2 s. Force
  either way with `"low_power": "on"` / `"off"` in scanner.json.
- **Pages without buttons**: a lite scanner starts on the Trip page (network
  counts plus the phone's distance, time and pace) and remembers whatever page
  it was last on. With no compass and no GPS, the Compass page shows
  `PHONE GPS`; the Map page centres on the phone's position if the phone app
  sends one (an optional extension, pi/README.md "Phone link extensions"),
  otherwise it waits for it.
- **Updating later** is the same as the full scanner
  ([README.md](README.md), "Updating later"); the profile in scanner.json is kept.
