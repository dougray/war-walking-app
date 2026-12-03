#!/usr/bin/env bash
# WarWalker scanner self test. Run ON THE PI after install.sh + reboot:
#
#   sudo warwalker-selftest            # everything, including the e-ink model picker and button presses
#   sudo warwalker-selftest --quick    # no e-ink pattern, no button presses (no prompts)
#
# Knows the hardware profile (scanner.json "profile", hardware.py): on a "lite"
# build (onboard radios only, e.g. a reflashed pwnagotchi) the 6E stick, GPS
# and compass checks are INFO "not fitted (lite)" instead of FAILs.
#
# Prints PASS / WARN / FAIL per check, with the fix for each FAIL. The e-ink and
# button tests need the GPIO pins, so the scanner service is stopped for them
# and started again at the end. Exit code = number of FAILs.
# `test && pass || fail` is used on purpose: pass() always returns 0.
# shellcheck disable=SC2015
set -u

QUICK=0
[[ "${1:-}" == "--quick" ]] && QUICK=1
if [[ $EUID -ne 0 ]]; then echo "run with sudo: sudo $0 $*" >&2; exit 1; fi

VENV_PY=/opt/warwalker/venv/bin/python
CONF=/etc/warwalker/scanner.json
PASSES=0; WARNS=0; FAILS=0
if [[ -t 1 ]]; then G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; B=$'\e[1m'; N=$'\e[0m'; else G='' Y='' R='' B='' N=''; fi

pass() { PASSES=$((PASSES+1)); printf '%sPASS%s  %s\n' "$G" "$N" "$1"; }
warn() { WARNS=$((WARNS+1)); printf '%sWARN%s  %s\n' "$Y" "$N" "$1"; [[ -n "${2:-}" ]] && printf '      fix: %s\n' "$2"; }
fail() { FAILS=$((FAILS+1)); printf '%sFAIL%s  %s\n' "$R" "$N" "$1"; [[ -n "${2:-}" ]] && printf '      fix: %s\n' "$2"; }
info() { printf '%sINFO%s  %s\n' "$B" "$N" "$1"; }
section() { printf '\n%s== %s%s\n' "$B" "$1" "$N"; }
conf() { python3 -c "import json,sys;print(json.load(open('$CONF')).get(sys.argv[1]) or sys.argv[2])" "$1" "$2" 2>/dev/null || echo "$2"; }
have() { command -v "$1" >/dev/null 2>&1; }

# pisugar-server's TCP API: one command, the reply line (empty on failure)
sugar() {
  local reply=""
  if { exec 3<>/dev/tcp/127.0.0.1/8423; } 2>/dev/null; then
    printf '%s\n' "$1" >&3
    IFS= read -r -t 3 reply <&3 || true
    exec 3<&- 3>&-
  fi
  printf '%s' "${reply#*: }"
}

if [[ ! -d /run/systemd/system ]]; then
  echo "WARN  systemd is not running as PID 1 (container / chroot?): service checks below will FAIL" >&2
fi

SERVICE_WAS_ACTIVE=0
systemctl is-active --quiet warwalker-scanner 2>/dev/null && SERVICE_WAS_ACTIVE=1

# ------------------------------------------------------------------ board
section "Board + hardware profile"
MODEL=$(tr -d '\0' < /proc/device-tree/model 2>/dev/null)
NCPU=$(nproc 2>/dev/null || echo 1)
info "${MODEL:-unknown board} ($(dpkg --print-architecture 2>/dev/null), $NCPU CPU$([[ $NCPU -gt 1 ]] && echo s))"
[[ $NCPU -le 1 ]] && info "single core: low-power pacing (e-ink every 10 s, Wi-Fi scan every 2 s)"
PROFILE_SETTING=$(conf profile auto)
PROFILE=$("$VENV_PY" -m warwalker_scanner.hardware "$PROFILE_SETTING" 2>/dev/null | awk '/^profile/ {print $2}')
if [[ -z "$PROFILE" ]]; then
  fail "could not run the profile check" "re-run sudo ~/warwalker-pi/install.sh (venv missing?)"
  PROFILE=full
elif [[ "$PROFILE_SETTING" == auto ]]; then
  info "profile $PROFILE (auto-detected; pin it with: sudo ~/warwalker-pi/install.sh --profile $PROFILE)"
else
  info "profile $PROFILE (scanner.json)"
fi
LITE=0; [[ $PROFILE == lite ]] && LITE=1

# ------------------------------------------------------------------ interfaces
section "Pi interfaces"
[[ -e /dev/i2c-1 ]] && pass "I2C bus 1 (/dev/i2c-1)" || fail "no /dev/i2c-1" "sudo raspi-config nonint do_i2c 0 && sudo reboot"
[[ -e /dev/spidev0.0 ]] && pass "SPI (/dev/spidev0.0)" || fail "no /dev/spidev0.0" "sudo raspi-config nonint do_spi 0 && sudo reboot"
if [[ $LITE -eq 1 ]]; then
  info "UART / GPS: not fitted (lite)"
else
  [[ -e /dev/serial0 ]] && pass "UART (/dev/serial0)" || fail "no /dev/serial0" "sudo raspi-config nonint do_serial_hw 0 && sudo reboot"
  if grep -q 'console=serial0' /boot/firmware/cmdline.txt 2>/dev/null; then
    fail "serial console still on the GPS UART" "sudo raspi-config nonint do_serial_cons 1 && sudo reboot"
  else
    pass "serial console off (GPS owns the UART)"
  fi
fi

# ------------------------------------------------------------------ Wi-Fi adapter
section "Wi-Fi 6E adapter (wlan1)"
if [[ $LITE -eq 1 ]]; then
  info "Wi-Fi 6E stick: not fitted (lite); scanning 2.4 GHz on the onboard wlan0"
else
# MT7921AU sticks: 0e8d:7961 (reference ID, e.g. ALFA AWUS036AXM, Tylogy),
# 0846:9060 (NETGEAR A8000).
MT7921_IDS='0e8d:7961|0846:9060'
if have lsusb && USBID=$(lsusb | grep -oiE "$MT7921_IDS" | head -n1) && [ -n "$USBID" ]; then
  pass "USB adapter $USBID (MT7921AU) present"
else
  fail "no MT7921AU stick on USB (0e8d:7961 or 0846:9060 in lsusb)" "check the OTG pigtail is in the Pi's USB port (inner one, not PWR); a different chip will not do 6 GHz"
fi
DRV=$(basename "$(readlink -f /sys/class/net/wlan1/device/driver 2>/dev/null)" 2>/dev/null)
if [[ "$DRV" == "mt7921u" ]]; then
  pass "wlan1 uses driver mt7921u"
elif [[ -e /sys/class/net/wlan1 ]]; then
  fail "wlan1 driver is '$DRV', expected mt7921u" "the udev rule names only mt7921u wlan1: sudo udevadm trigger -c add -s net; check /etc/udev/rules.d/70-warwalker-wlan.rules"
else
  fail "no wlan1 interface" "sudo apt install firmware-misc-nonfree && sudo reboot; then: dmesg | grep -i mt7921"
fi

if iw reg get 2>/dev/null | grep -q 'country US'; then
  pass "regulatory domain US"
else
  fail "regulatory domain is not US ($(iw reg get 2>/dev/null | grep -m1 country))" "sudo iw reg set US; permanent: sudo raspi-config nonint do_wifi_country US"
fi

if [[ -e /sys/class/net/wlan1 ]]; then
  ip link set wlan1 up 2>/dev/null
  if ip -br link show wlan1 | grep -qw 'UP\|DORMANT\|UNKNOWN' || ip link show wlan1 | grep -q '<.*UP.*>'; then
    pass "wlan1 is up"
  else
    fail "wlan1 will not come up" "rfkill list; sudo rfkill unblock wifi"
  fi
  PHY=$(iw dev wlan1 info 2>/dev/null | awk '/wiphy/ {print "phy"$2}')
  if [[ -n "$PHY" ]] && iw phy "$PHY" info 2>/dev/null | grep -E '\* 59[5-9][0-9](\.0)? MHz' | grep -vq disabled; then
    pass "6 GHz channels enabled on $PHY"
  else
    fail "6 GHz channels disabled on wlan1" "needs regdomain US (above) and a 6E-capable MT7921AU; then sudo reboot"
  fi
  if ! SCAN=$(timeout 25 iw dev wlan1 scan 2>&1); then
    fail "iw scan on wlan1 failed: $(echo "$SCAN" | tail -1)" "-100 = interface down (sudo ip link set wlan1 up); -16 = busy, run again"
  else
    read -r N24 N5 N6 < <(echo "$SCAN" | awk '/^\tfreq:/ {f=$2+0; if (f<3000) a++; else if (f<5925) b++; else c++} END {print a+0, b+0, c+0}')
    [[ $N24 -gt 0 ]] && pass "wlan1 scan 2.4 GHz: $N24 BSS" || warn "wlan1 scan 2.4 GHz: none seen" "normal only if no 2.4 GHz networks are near"
    [[ $N5 -gt 0 ]] && pass "wlan1 scan 5 GHz: $N5 BSS" || warn "wlan1 scan 5 GHz: none seen" "move near a 5 GHz router and run again"
    [[ $N6 -gt 0 ]] && pass "wlan1 scan 6 GHz: $N6 BSS" || warn "wlan1 scan 6 GHz: none seen" "6 GHz needs a Wi-Fi 6E router nearby; the channel check above is what matters"
  fi
fi
fi  # not lite
if W0=$(timeout 15 iw dev wlan0 scan 2>/dev/null); then
  pass "onboard wlan0 scans (2.4 GHz): $(echo "$W0" | grep -c '^BSS ') BSS"
  if ip -4 -br addr show wlan0 2>/dev/null | grep -q UP; then pass "wlan0 still connected after the scan ($(ip -4 -br addr show wlan0 | awk '{print $3}'))"; fi
elif [[ $LITE -eq 1 ]]; then
  fail "wlan0 scan failed (the only Wi-Fi radio on a lite build)" "busy while connecting to home Wi-Fi: run again; rfkill list; sudo rfkill unblock wifi"
else
  warn "wlan0 scan failed" "busy while connecting to home Wi-Fi; run again"
fi

# ------------------------------------------------------------------ Bluetooth
section "Bluetooth (BLE scan + phone link)"
if systemctl is-active --quiet bluetooth 2>/dev/null; then pass "bluetooth.service running"; else fail "bluetooth.service not running" "sudo systemctl enable --now bluetooth"; fi
# The MT7921AU stick is Wi-Fi + Bluetooth, so there can be two controllers and
# the stick's can be hci0. The scanner picks one (bt_adapter in scanner.json,
# default "auto" = the onboard UART one); show what it sees and picks.
BT_SETTING=$(python3 -c "import json;c=json.load(open('$CONF'));print(c.get('bt_adapter') or c.get('ble_adapter') or 'auto')" 2>/dev/null || echo auto)
BTPICK=$("$VENV_PY" -m warwalker_scanner.btadapter "$BT_SETTING" 2>/dev/null)
HCI=$(echo "$BTPICK" | awk '/^chosen/ {print $2; exit}')
while read -r _ name kind; do
  [[ -n "$name" ]] && printf '      found %s %s\n' "$name" "${kind%% /*}"
done < <(echo "$BTPICK" | grep '^found')
if [[ -z "$HCI" ]]; then
  fail "could not run the controller picker" "re-run sudo ~/warwalker-pi/install.sh (venv missing?)"
  HCI=hci0
elif ! echo "$BTPICK" | grep -q '^found'; then
  fail "no Bluetooth controller in /sys/class/bluetooth" "sudo rfkill unblock bluetooth && sudo systemctl restart bluetooth; check dmesg | grep -i -e hci -e bluetooth"
else
  pass "scanner uses $HCI ($(echo "$BTPICK" | sed -n 's/^chosen [^ ]* //p'))"
  if echo "$BTPICK" | grep '^found' | grep -q '(USB)'; then
    if echo "$BTPICK" | grep "^found $HCI " | grep -q '(USB)'; then
      warn "the scanner is on the Wi-Fi stick's USB Bluetooth" "use the onboard one: set \"bt_adapter\": \"auto\" in $CONF (or disable the stick's BT, pi/README.md 'Bluetooth controller')"
    else
      pass "the Wi-Fi stick's USB Bluetooth is present but left idle"
    fi
  fi
fi
LOGGED=$(journalctl -u warwalker-scanner -b --no-pager 2>/dev/null | grep -o 'Bluetooth controller hci[0-9]*' | tail -1)
if [[ -n "$LOGGED" && "${LOGGED##* }" != "$HCI" ]]; then
  warn "the running scanner chose ${LOGGED##* }, this check picks $HCI (controller appeared late?)" "sudo systemctl restart warwalker-scanner"
fi
POWERED=$(timeout 5 busctl get-property org.bluez "/org/bluez/$HCI" org.bluez.Adapter1 Powered 2>/dev/null)
ALIAS=$(timeout 5 busctl get-property org.bluez "/org/bluez/$HCI" org.bluez.Adapter1 Alias 2>/dev/null | sed -n 's/^s "\(.*\)"$/\1/p')
if [[ "$POWERED" == "b true" ]]; then
  pass "$HCI powered (${ALIAS:-?})"
else
  fail "$HCI not powered / not found" "sudo rfkill unblock bluetooth && sudo systemctl restart bluetooth"
fi
if [[ $SERVICE_WAS_ACTIVE -eq 1 ]]; then
  ACT=$(timeout 5 busctl get-property org.bluez "/org/bluez/$HCI" org.bluez.LEAdvertisingManager1 ActiveInstances 2>/dev/null | awk '{print $2}')
  if [[ -n "$ACT" && "$ACT" != "0" ]]; then
    pass "advertising on $HCI ($ACT instance) - phone sees ${ALIAS:-WarWalker}"
  else
    fail "scanner is running but nothing is advertised on $HCI" "journalctl -u warwalker-scanner | grep -i -e gatt -e advert -e 'Bluetooth controller'"
  fi
else
  warn "scanner service not running, advert not checked" "sudo systemctl start warwalker-scanner, then run this again"
fi

# ------------------------------------------------------------------ GPS + compass
section "GPS (BN-880 on UART) + compass (I2C)"
I2C=$(i2cdetect -y 1 2>/dev/null)
I2CA=$(echo "$I2C" | tail -n +2 | cut -c5-)   # cells only, no row labels
if [[ $LITE -eq 1 ]]; then
  info "GPS: not fitted (lite); rows go to the phone with no fix and the phone geotags them"
  info "compass: not fitted (lite); the e-ink shows NO HDG"
else
if systemctl is-active --quiet gpsd.socket 2>/dev/null || systemctl is-active --quiet gpsd 2>/dev/null; then pass "gpsd running"; else fail "gpsd not running" "sudo systemctl enable --now gpsd.socket"; fi
GP=$(timeout 15 gpspipe -w -n 12 2>/dev/null)
if echo "$GP" | grep -q '"class":"TPV"'; then
  MODE=$(echo "$GP" | grep '"class":"TPV"' | tail -1 | sed -n 's/.*"mode":\([0-9]\).*/\1/p')
  USED=$(echo "$GP" | grep '"class":"SKY"' | tail -1 | grep -o '"used":true' | wc -l)
  SEEN=$(echo "$GP" | grep '"class":"SKY"' | tail -1 | grep -o '"PRN"' | wc -l)
  if [[ "${MODE:-0}" -ge 2 ]]; then
    pass "GPS fix ${MODE}D, $USED satellites used of $SEEN seen"
  else
    warn "GPS talking but no fix yet ($USED used / $SEEN seen)" "outdoors with clear sky; a cold start takes 1-5 min"
  fi
else
  fail "no TPV from gpsd" "wiring: GPS TX -> Pi pin 10 (RXD), GPS RX -> pin 8 (TXD), VCC 3.3 V pin 17; check: sudo cat /dev/serial0 shows \$GN lines"
fi
if echo "$I2CA" | grep -qw 0d; then
  pass "compass QMC5883L at 0x0d"
elif echo "$I2CA" | grep -qw 1e; then
  pass "compass HMC5883L at 0x1e"
else
  fail "no compass at 0x0d / 0x1e" "BN-880 SDA -> pin 3, SCL -> pin 5 (shared with PiSugar); some BN-880 label SDA/SCL swapped"
fi
fi  # not lite

# ------------------------------------------------------------------ battery
section "Battery board"
BAT_SETTING=$(conf battery auto)
BATOUT=$("$VENV_PY" -m warwalker_scanner.battery "$BAT_SETTING" 2>/dev/null)
BACKEND=$(echo "$BATOUT" | awk '/^backend/ {print $2}')
info "battery backend: ${BACKEND:-unknown} (scanner.json \"battery\": \"$BAT_SETTING\")"
case "$BACKEND" in
  pisugar)
    if echo "$I2CA" | grep -qw 57; then pass "PiSugar 3 MCU at 0x57"
    elif echo "$I2CA" | grep -qw 75; then pass "PiSugar 2 at 0x75"
    else fail "no PiSugar at 0x57 / 0x75" "PiSugar not seated: check the pogo pins touch the header pads, battery switch on"; fi
    if systemctl is-active --quiet pisugar-server 2>/dev/null; then
      pass "pisugar-server running"
      BAT=$(sugar "get battery"); CHG=$(sugar "get battery_charging")
      if [[ -n "$BAT" ]]; then pass "battery ${BAT%%.*}% (charging: ${CHG:-?})"; else fail "pisugar-server not answering on 127.0.0.1:8423" "sudo systemctl restart pisugar-server"; fi
    else
      fail "pisugar-server not installed / running" "bringup/README.md step 5 (PiSugar installer; choose your PiSugar model)"
    fi ;;
  upslite)
    pass "UPS-Lite fuel gauge at 0x36"
    READING=$(echo "$BATOUT" | sed -n 's/^reading //p')
    if [[ -n "$READING" && "$READING" != none ]]; then pass "battery $READING"; else fail "fuel gauge not answering" "UPS-Lite seated on the pogo pins? i2cdetect -y 1 should show 36"; fi
    [[ "$READING" == *"charging=?"* ]] && warn "charge detect on GPIO$(conf upslite_charge_pin 4) unavailable" "older UPS-Lite boards have no charge pin; the % still works" ;;
  none)
    info "no battery board found (nothing at 0x57 / 0x75 / 0x36, no pisugar-server): the header hides the battery icon" ;;
  *)
    fail "could not run the battery check" "re-run sudo ~/warwalker-pi/install.sh" ;;
esac

# ------------------------------------------------------------------ clock
section "Clock"
YEAR=$(date -u +%Y)
NTP=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)
if [[ $YEAR -ge 2026 ]]; then pass "system clock $(date '+%F %T %Z') (NTP synchronized: ${NTP:-?})"; else fail "system clock says $YEAR" "connect home Wi-Fi for NTP, or wait for a GPS fix (the scanner sets the clock from GPS)"; fi
[[ "$(timedatectl show -p Timezone --value 2>/dev/null)" == "America/Chicago" ]] && pass "time zone America/Chicago" || warn "time zone is $(timedatectl show -p Timezone --value 2>/dev/null)" "sudo timedatectl set-timezone America/Chicago"
RTC=""
[[ "$BACKEND" == pisugar ]] && RTC=$(sugar "get rtc_time")
if [[ "$BACKEND" != pisugar ]]; then
  info "no RTC (only a PiSugar has one): the clock comes from NTP at home, then the phone's time command"
elif [[ -n "$RTC" ]]; then
  RTC_S=$(date -d "$RTC" +%s 2>/dev/null || echo 0)
  DIFF=$(( RTC_S - $(date +%s) )); DIFF=${DIFF#-}
  if [[ $(date -u -d "@$RTC_S" +%Y) -lt 2026 ]]; then
    warn "PiSugar RTC not set ($RTC)" "once the clock is right: sudo bash -c 'printf \"rtc_pi2rtc\\n\" > /dev/tcp/127.0.0.1/8423' (the scanner also does this after a GPS fix)"
  elif [[ $DIFF -gt 5 ]]; then
    warn "PiSugar RTC is ${DIFF}s off" "the scanner writes the RTC after its next GPS fix; or by hand: sudo bash -c 'printf \"rtc_pi2rtc\\n\" > /dev/tcp/127.0.0.1/8423'"
  else
    pass "PiSugar RTC $RTC"
  fi
else
  warn "could not read the PiSugar RTC" "pisugar-server needed (above)"
fi

# ------------------------------------------------------------------ e-ink + buttons (need the GPIO pins)
section "E-ink"
EPD_SETTING=$(conf epd_model auto)
EPD_SAVED=$("$VENV_PY" -m warwalker_scanner.display --show 2>/dev/null)
if [[ "$EPD_SETTING" != auto ]]; then
  info "e-ink model $EPD_SETTING (fixed in scanner.json \"epd_model\")"
else
  info "e-ink model ${EPD_SAVED:-V4} ($([[ -f /etc/warwalker/epd-model ]] && echo "picked earlier, /etc/warwalker/epd-model" || echo "default; not picked yet"))"
fi
if [[ $QUICK -eq 0 ]]; then
  section "E-ink model picker + buttons (scanner paused for this)"
  systemctl stop warwalker-scanner 2>/dev/null   # it holds the GPIO / SPI pins
  # Waveshare sold the 2.13" panel as V2, V3 and V4 with different drivers and
  # the label is often hidden under a case. Draw the same labelled page with
  # each driver; the right one shows a clean page with its number on it.
  echo "      Watch the e-ink. Each driver draws a page with its number (V2, V3, V4)."
  echo "      A wrong driver shows nothing, noise, or a shifted / half page."
  PICK=""
  for M in V2 V3 V4; do
    echo "      Drawing with the $M driver..."
    if ! timeout 45 "$VENV_PY" -m warwalker_scanner.display --test "$M" 2>/dev/null; then
      echo "      ($M driver errored or timed out - that is normal for the wrong model)"
    fi
    read -r -t 60 -p "      Which one looks right? 2/3/4 (Enter = try the next driver) " A || A=""
    case "$A" in 2|3|4|V2|V3|V4|v2|v3|v4) PICK=V${A: -1}; break ;; esac
  done
  if [[ -z "$PICK" ]]; then
    read -r -t 60 -p "      Which one looked right? 2/3/4 (Enter = none) " A || A=""
    case "$A" in 2|3|4|V2|V3|V4|v2|v3|v4) PICK=V${A: -1} ;; esac
  fi
  if [[ -n "$PICK" ]]; then
    "$VENV_PY" -m warwalker_scanner.display --save "$PICK" >/dev/null && pass "e-ink model $PICK saved (used while scanner.json says \"epd_model\": \"auto\")"
    timeout 45 "$VENV_PY" -m warwalker_scanner.display --test "$PICK" >/dev/null 2>&1
    [[ "$EPD_SETTING" != auto && "$EPD_SETTING" != "$PICK" ]] && warn "scanner.json fixes epd_model to $EPD_SETTING" "set \"epd_model\": \"auto\" in $CONF to use $PICK"
  else
    fail "no e-ink driver drew a clean page" "HAT seated on all 40 pins? FPC cable latched? SPI on? Driver backend: re-run sudo ~/warwalker-pi/install.sh; 'E-ink driver' in pi/README.md"
  fi
  PREV=$(python3 -c "import json;print(json.load(open('$CONF')).get('button_prev_pin',5))" 2>/dev/null || echo 5)
  NEXT=$(python3 -c "import json;print(json.load(open('$CONF')).get('button_next_pin',6))" 2>/dev/null || echo 6)
  for pair in "PREV:$PREV" "NEXT:$NEXT"; do
    NAME=${pair%%:*}; PIN=${pair##*:}
    echo "      Press the $NAME button (GPIO$PIN) within 10 s..."
    if "$VENV_PY" -c "
import sys
from gpiozero import Button
b = Button($PIN, pull_up=True, bounce_time=0.05)
sys.exit(0 if b.wait_for_press(timeout=10) else 1)" 2>/dev/null; then
      pass "$NAME button (GPIO$PIN)"
    elif [[ $LITE -eq 1 ]]; then
      info "$NAME button not seen on GPIO$PIN: fine if none is fitted (pages then stay put; the phone shows everything)"
    else
      fail "$NAME button not seen on GPIO$PIN" "one switch leg to GPIO$PIN (pin $([[ $PIN == 5 ]] && echo 29 || echo 31)), the other to GND (pin $([[ $PIN == 5 ]] && echo 30 || echo 34)); use the diagonal legs"
    fi
  done
  if [[ "$BACKEND" == pisugar ]] && systemctl is-active --quiet pisugar-server 2>/dev/null; then
    echo "      Press the middle (PiSugar) button once within 10 s..."
    GOT=""
    if { exec 4<>/dev/tcp/127.0.0.1/8423; } 2>/dev/null; then
      END=$((SECONDS+10))
      while [[ $SECONDS -lt $END ]]; do
        IFS= read -r -t 1 L <&4 || continue
        case "$L" in single|double|long) GOT=$L; break;; esac
      done
      exec 4<&- 4>&-
    fi
    [[ -n "$GOT" ]] && pass "PiSugar button ($GOT)" || fail "no PiSugar button event" "middle switch to PiSugar pads (case README, Wiring); in the PiSugar web UI (port 8421) leave the button actions empty"
  fi
fi

# ------------------------------------------------------------------ service
section "WarWalker service"
systemctl is-enabled --quiet warwalker-scanner 2>/dev/null && pass "enabled at boot" || fail "not enabled" "sudo systemctl enable warwalker-scanner"
if [[ $SERVICE_WAS_ACTIVE -eq 1 || $QUICK -eq 0 ]]; then systemctl start warwalker-scanner; sleep 5; fi
if systemctl is-active --quiet warwalker-scanner 2>/dev/null; then
  pass "running ($(systemctl show -p ActiveEnterTimestamp --value warwalker-scanner))"
else
  fail "not running" "journalctl -u warwalker-scanner -b --no-pager | tail -40"
fi
CRASH=$(journalctl -u warwalker-scanner -b --no-pager 2>/dev/null | grep -c 'crashed (restart')
[[ $CRASH -eq 0 ]] && pass "no task crashes this boot" || warn "$CRASH task restart(s) this boot" "journalctl -u warwalker-scanner -b | grep -A20 crashed"
# shellcheck disable=SC2012  # our own WigleWifi_<date>.csv names
LAST=$(ls -t /var/lib/warwalker/WigleWifi_*.csv 2>/dev/null | head -1)
if [[ -n "$LAST" ]]; then
  pass "session log $(basename "$LAST") ($(($(wc -l < "$LAST") - 2)) rows)"
  case "$(basename "$LAST")" in *1970*|*2000-*) warn "session named from a wrong clock" "fix the clock (above); new sessions get the right name";; esac
elif [[ $LITE -eq 1 ]]; then
  info "no session CSV rows on a lite build: with no GPS every row goes to the phone, which geotags it"
else
  warn "no session CSV yet" "rows are only written with a GPS fix"
fi

printf '\n%s%d PASS, %d WARN, %d FAIL%s\n' "$B" "$PASSES" "$WARNS" "$FAILS" "$N"
exit "$FAILS"
