# Wiring

![Wiring](wiring.png)

The pins match the code: `button_prev_pin = 5` and `button_next_pin = 6`
(`warwalker_scanner/config.py`, `/etc/warwalker/scanner.json`). They also
match Waveshare's `epd2in13_V4` driver (RST 17, DC 25, CS 8, BUSY 24, PWR 18),
gpsd on `/dev/serial0`, and the compass + PiSugar on I2C bus 1. The routing
follows the case README.

## What connects where

Pin = physical header pin, with the BCM GPIO in brackets.

| Part | Its pin | Pi pin | Notes |
|---|---|---|---|
| **e-Paper HAT V4** | (whole header) | 1-40 | Plugs on. It uses 3V3 (1), GND (6), MOSI (19 [GPIO10]), SCLK (23 [GPIO11]), CE0 (24 [GPIO8]), DC (22 [GPIO25]), RST (11 [GPIO17]), BUSY (18 [GPIO24]) and PWR (12 [GPIO18]). |
| **BN-880** | VCC | 17 (3V3) | **3.3 V, not 5 V.** The compass's I2C pull-ups go to its VCC, and the Pi's pins are 3.3 V only. |
| | GND | 14 | |
| | TX | 10 [GPIO15 RXD] | Crossed: the GPS talks, the Pi listens |
| | RX | 8 [GPIO14 TXD] | |
| | SDA | 3 [GPIO2] | Shared with the PiSugar, no address clash |
| | SCL | 5 [GPIO3] | |
| **PREV switch** | leg A / leg B | 29 [GPIO5] / 30 (GND) | Use two **diagonal** legs of the 4-leg switch (the legs on each side are joined). Internal pull-up, no resistor. |
| **NEXT switch** | leg A / leg B | 31 [GPIO6] / 34 (GND) | Same. |
| **Middle switch (MARK)** | two legs | PiSugar 3 pads | Per the case README: PiSugar pad 9 (custom button) and pad 2 (BAT). Check the pad numbers on the PiSugar 3 silkscreen and its docs before soldering. pisugar-server reports single / double / long presses. |
| **PiSugar 3** | pogo pins | 2, 4 (5V), 6 (GND), 3, 5 (I2C) | Nothing to solder. It screws to the Pi, and the pogo pins touch the header pads from below. |
| **Wi-Fi 6E stick** | USB-A | Pi **USB** port (inner micro-USB, not PWR) | Through the right-angle OTG pigtail |

## Soldering, in the case's order

The HAT covers the top of the header, so the GPS and button wires go on the
**pin tails under the Pi** (the side the PiSugar sits on). There is only
about 3.5 mm there:

1. Cut 28-30 AWG wires about 10 cm long. Tin them, and keep each joint flat
   against the pin tail, not blobbed.
2. Solder the GPS wires (pins 3, 5, 8, 10, 14, 17) and the PREV / NEXT wires
   (29, 30, 31, 34) **before** the PiSugar goes on.
3. Use heat-shrink or Kapton tape on the joints near the PiSugar's pogo pins,
   since a short there puts 5 V where it shouldn't be.
4. Solder the switch ends after the switches sit in the case's holder
   (ASSEMBLY.md, step 3).

## Check before power

With a multimeter on continuity, no power connected:

- Pin 17 to BN-880 VCC beeps. Pin 17 to pin 2 or 4 (5 V) does **not** beep.
- Pin 8 to BN-880 RX beeps, and pin 10 to BN-880 TX beeps.
- Pin 29 to pin 30 beeps only while PREV is pressed. The same goes for 31 to 34 with NEXT.

Then `sudo warwalker-selftest` on the Pi (see README.md) checks everything live.
