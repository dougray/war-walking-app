#!/usr/bin/env bash
# WarWalker scanner installer for Raspberry Pi OS Bookworm Lite, 64-bit or
# 32-bit (armhf), on a Pi Zero 2 W or a Pi Zero W (ARMv6, single core).
#
#   sudo ~/warwalker-pi/install.sh                    (after copying pi/ over, see bringup/README.md)
#   sudo ~/warwalker-pi/install.sh --profile lite     (onboard radios only, e.g. a reflashed pwnagotchi;
#                                                      see bringup/PWNAGOTCHI.md)
#
# --profile full|lite|auto (or WARWALKER_PROFILE=...): "full" = Wi-Fi 6E stick +
# BN-880 GPS/compass (gpsd, UART, wlan1 udev rule); "lite" skips those; "auto"
# (default) keeps what /etc/warwalker/scanner.json says, and the scanner
# detects the hardware at start. An explicit --profile is written to the config.
#
# Safe to run again (idempotent). Reboot afterwards. Does NOT install
# pisugar-server for you (it is a vendor script); see the step it prints.
#
# WARWALKER_DRYRUN=1 sudo -E ./install.sh
#   For testing in a Bookworm container / VM with no Pi hardware and no
#   systemd as PID 1. Everything that touches the kernel, hardware or running
#   services (raspi-config, iw, rfkill, systemctl) is printed instead of run.
#   Packages, the venv, the Waveshare driver, config, udev rule and unit files
#   are still installed for real. Never set it on the Pi itself.
set -euo pipefail

PROFILE=${WARWALKER_PROFILE:-auto}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE=${2:-}; shift 2 ;;
    --profile=*) PROFILE=${1#*=}; shift ;;
    --lite) PROFILE=lite; shift ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "unknown option $1 (try --help)" >&2; exit 2 ;;
  esac
done
case "$PROFILE" in full|lite|auto) ;; *) echo "--profile must be full, lite or auto" >&2; exit 2 ;; esac

if [[ $EUID -ne 0 ]]; then echo "run with sudo" >&2; exit 1; fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX=/opt/warwalker
VENV=$PREFIX/venv
EPAPER=$PREFIX/e-Paper
EPAPER_REV=${EPAPER_REV:-master}   # pin a commit here for reproducible installs
DRYRUN=${WARWALKER_DRYRUN:-0}

ARCH=$(dpkg --print-architecture)   # arm64 | armhf
MODEL=$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || echo "unknown (not a Pi?)")
echo "== $MODEL, $ARCH, $(nproc) CPU(s), profile $PROFILE"
LITE=0; [[ $PROFILE == lite ]] && LITE=1

# hardware / kernel / service actions go through here so a dry run skips them
hw() {
  if [[ $DRYRUN == 1 ]]; then echo "   [dry-run] would run: $*"; else "$@"; fi
}

# a running scanner holds the e-ink GPIO pins; the driver check below needs them
hw systemctl stop warwalker-scanner.service 2>/dev/null || true

echo "== apt packages"
apt-get update
# gpsd-tools has gpspipe/cgps/gpsmon; gpsd-clients would add matplotlib,
# scipy and GTK (~250 MB) for the X11 tools only.
# python3-pil from apt: Pillow is then never built (no wheel for every armv6 /
# Python combination); the venv sees it through --system-site-packages. Debian
# backports Pillow's security fixes into this package (9.4.0 + debian patches),
# so unattended-upgrades below is what keeps it patched, not the version number.
PKGS=(iw bluez i2c-tools usbutils git
      python3-venv python3-pip python3-dev python3-pil
      python3-gpiozero python3-lgpio python3-spidev
      fonts-dejavu-core iproute2 rfkill unattended-upgrades)
# full build only: gpsd for the BN-880, firmware for the MT7921AU stick
[[ $LITE == 1 ]] || PKGS+=(gpsd gpsd-tools firmware-misc-nonfree)
apt-get install -y --no-install-recommends "${PKGS[@]}"

echo "== automatic security updates (Pillow, BlueZ, kernel ...)"
# 64-bit Raspberry Pi OS gets security fixes from debian-security; 32-bit is
# built from Raspbian, which has no separate security suite. Allow both, plus
# the Raspberry Pi archive. Upgrades never reboot the scanner on their own.
cat > /etc/apt/apt.conf.d/52warwalker-unattended <<'UU'
Unattended-Upgrade::Origins-Pattern {
        "origin=Debian,codename=${distro_codename},label=Debian-Security";
        "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
        "origin=Raspbian,codename=${distro_codename},label=Raspbian";
        "origin=Raspberry Pi Foundation,codename=${distro_codename},label=Raspberry Pi Foundation";
};
Unattended-Upgrade::Automatic-Reboot "false";
UU
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'AU'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
AU

echo "== interfaces: I2C (compass, battery board), SPI (e-ink)"
hw raspi-config nonint do_i2c 0
hw raspi-config nonint do_spi 0
if [[ $LITE == 0 ]]; then
  echo "== UART hardware on / console off (GPS)"
  hw raspi-config nonint do_serial_hw 0
  hw raspi-config nonint do_serial_cons 1
fi

echo "== Wi-Fi regulatory domain US (needed for 5/6 GHz channels)"
hw raspi-config nonint do_wifi_country US || true
echo "options cfg80211 ieee80211_regdom=US" > /etc/modprobe.d/warwalker-regdom.conf
hw iw reg set US || true
hw rfkill unblock wifi || true
hw rfkill unblock bluetooth || true

if [[ $LITE == 0 ]]; then
echo "== wlan1 = MT7921AU adapter, kept away from NetworkManager"
install -m 0644 "$HERE/systemd/70-warwalker-wlan.rules" /etc/udev/rules.d/70-warwalker-wlan.rules
mkdir -p /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/99-warwalker.conf <<'NM'
[keyfile]
unmanaged-devices=interface-name:wlan1
NM

echo "== gpsd on the UART (BN-880, 9600 baud default)"
cat > /etc/default/gpsd <<'GPSD'
START_DAEMON="true"
USBAUTO="false"
DEVICES="/dev/serial0"
GPSD_OPTIONS="-n -s 9600"
GPSD
hw systemctl enable gpsd.socket gpsd.service
else
  echo "== lite: no 6E stick, no GPS (wlan0 stays with NetworkManager; scanning it is passive to the connection)"
fi

echo "== Bluetooth on"
hw systemctl enable bluetooth.service

echo "== Python venv + package"
mkdir -p $PREFIX
# system site packages: gpiozero/lgpio/spidev come from apt (they need the Pi's native libs)
python3 -m venv --system-site-packages $VENV
# 32-bit Pi OS: prebuilt armv6l / armv7l wheels come from piwheels.org.
# Raspberry Pi OS already lists it in /etc/pip.conf; add it if that is missing
# (a 64-bit system needs nothing: PyPI has aarch64 wheels).
if [[ $ARCH == armhf ]] && ! grep -qs piwheels /etc/pip.conf; then
  export PIP_EXTRA_INDEX_URL=https://www.piwheels.org/simple
  echo "   using piwheels.org for armhf wheels"
fi
$VENV/bin/pip install --upgrade pip
# Build from a scratch copy: building in ~/warwalker-pi would leave root-owned
# build/ and *.egg-info there (stale modules, and the next copy-over can't
# delete them). --force-reinstall --no-deps: same version number, new code.
SRC=$(mktemp -d)
trap 'rm -rf "$SRC"' EXIT
cp -a "$HERE/." "$SRC/"
rm -rf "$SRC/build" "$SRC"/*.egg-info
$VENV/bin/pip install "${SRC}[pi]"
$VENV/bin/pip install --force-reinstall --no-deps "$SRC"

echo "== Waveshare e-Paper drivers (epd2in13_V2 / V3 / V4; the selftest picks one)"
# Only the Python lib is checked out: the whole repo is ~2 GB of files
# (Arduino, STM32, images), slow to write on the Pi's SD card.
if [[ ! -d $EPAPER/.git ]]; then
  git clone --depth 50 --filter=blob:none --no-checkout https://github.com/waveshareteam/e-Paper.git $EPAPER
fi
git -C $EPAPER sparse-checkout set RaspberryPi_JetsonNano/python/lib
git -C $EPAPER fetch --depth 50 --filter=blob:none origin "$EPAPER_REV" && git -C $EPAPER checkout -q FETCH_HEAD
SITE=$($VENV/bin/python -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')
echo "$EPAPER/RaspberryPi_JetsonNano/python/lib" > "$SITE/waveshare-epaper.pth"
# A bare import is not enough: Waveshare's epdconfig picks its GPIO backend at
# import time (RaspberryPi if /proc/cpuinfo mentions "Raspberry", else
# SunriseX3 / JetsonNano). If it picked the wrong one the import may still
# "work" and the panel stays blank. Check which one it chose.
if $VENV/bin/python - <<'PY'
import sys
from waveshare_epd import epdconfig, epd2in13_V2, epd2in13_V3, epd2in13_V4  # noqa: F401
impl = type(epdconfig.implementation).__name__
print("waveshare_epd importable, GPIO backend:", impl)
sys.exit(0 if impl == "RaspberryPi" else 3)
PY
then :; elif [[ $DRYRUN == 1 ]]; then
  echo "   [dry-run] expected off a Pi: /proc/cpuinfo has no 'Raspberry', so the driver picks another backend"
else
  echo "!! Waveshare driver not usable on this Pi (see pi/README.md, 'E-ink driver')." >&2
  echo "!! The scanner still runs headless; fix the driver, then re-run install.sh." >&2
fi

echo "== self test helper"
install -m 0755 "$HERE/bringup/selftest.sh" /usr/local/bin/warwalker-selftest

echo "== config + data"
mkdir -p /etc/warwalker /var/lib/warwalker
[[ -f /etc/warwalker/scanner.json ]] || install -m 0644 "$HERE/scanner.example.json" /etc/warwalker/scanner.json
if [[ $PROFILE != auto ]]; then
  # write the explicit profile; other keys are kept
  $VENV/bin/python - "$PROFILE" <<'PY'
import json, sys
p = "/etc/warwalker/scanner.json"
c = json.load(open(p))
c["profile"] = sys.argv[1]
if sys.argv[1] == "lite":
    c["wifi_ifaces"] = {"wlan0": ["2.4"]}
json.dump(c, open(p + ".tmp", "w"), indent=2)
PY
  mv /etc/warwalker/scanner.json.tmp /etc/warwalker/scanner.json
  echo "   profile $PROFILE written to /etc/warwalker/scanner.json"
fi

echo "== systemd unit"
install -m 0644 "$HERE/systemd/warwalker-scanner.service" /etc/systemd/system/warwalker-scanner.service
hw systemctl daemon-reload
hw systemctl enable warwalker-scanner.service

if [[ $LITE == 1 ]]; then
cat <<'NEXT'

Done (lite profile). Next:

1. sudo reboot
2. sudo warwalker-selftest      (picks the e-ink model: V2 / V3 / V4, and
                                 shows which battery board it found)
Battery: a UPS-Lite works with nothing else installed. A PiSugar 2 / 3 needs
pisugar-server (see bringup/README.md step 5); the scanner finds it on its own.
Logs:
     journalctl -u warwalker-scanner -f
NEXT
exit 0
fi
cat <<'NEXT'

Done. Two manual steps, then reboot:

1. PiSugar 3 power manager (battery, RTC, button). Vendor installer:
     curl -fsSL https://cdn.pisugar.com/release/pisugar-power-manager.sh -o /tmp/pisugar.sh
     less /tmp/pisugar.sh        # read it first
     sudo bash /tmp/pisugar.sh -c release
   Choose "PiSugar 3". Then in its web UI (http://<pi>:8421) leave the
   custom button actions EMPTY so single/double/long reach WarWalker.

2. sudo reboot

Check afterwards (every subsystem, PASS/FAIL with fixes):
     sudo warwalker-selftest
Logs:
     journalctl -u warwalker-scanner -f
NEXT
