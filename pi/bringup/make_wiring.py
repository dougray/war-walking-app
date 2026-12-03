"""Draws bringup/wiring.png: the Pi Zero 2 W header and what connects to each pin.

    python bringup/make_wiring.py            (from pi/, needs Pillow)

The pin table here must match warwalker_scanner/config.py (button pins),
the Waveshare epd2in13_V4 driver (RST 17, DC 25, CS 8, BUSY 24, PWR 18),
README.md "Wiring" and the case README's routing.
"""

import os

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
FONTS = os.path.join(HERE, "..", "warwalker_scanner", "fonts")

# subsystem -> colour
C = {
    "eink": (37, 99, 235),
    "gps": (22, 163, 74),
    "i2c": (147, 51, 234),
    "btn": (234, 88, 12),
    "sugar": (190, 18, 60),
    "pwr": (100, 100, 100),
    "free": (190, 190, 190),
}

# physical pin -> (label, subsystem, what)
PINS = {
    1: ("3V3", "eink", "e-ink VCC (HAT)"),
    2: ("5V", "sugar", "PiSugar pogo (feeds Pi)"),
    3: ("GPIO2 SDA", "i2c", "PiSugar + BN-880 SDA"),
    4: ("5V", "sugar", "PiSugar pogo"),
    5: ("GPIO3 SCL", "i2c", "PiSugar + BN-880 SCL"),
    6: ("GND", "sugar", "PiSugar pogo + e-ink GND"),
    7: ("GPIO4", "free", ""),
    8: ("GPIO14 TXD", "gps", "-> BN-880 RX"),
    9: ("GND", "pwr", ""),
    10: ("GPIO15 RXD", "gps", "<- BN-880 TX"),
    11: ("GPIO17", "eink", "e-ink RST"),
    12: ("GPIO18", "eink", "e-ink PWR"),
    13: ("GPIO27", "free", ""),
    14: ("GND", "gps", "BN-880 GND"),
    15: ("GPIO22", "free", ""),
    16: ("GPIO23", "free", ""),
    17: ("3V3", "gps", "BN-880 VCC (3.3 V!)"),
    18: ("GPIO24", "eink", "e-ink BUSY"),
    19: ("GPIO10 MOSI", "eink", "e-ink DIN"),
    20: ("GND", "pwr", ""),
    21: ("GPIO9 MISO", "free", ""),
    22: ("GPIO25", "eink", "e-ink DC"),
    23: ("GPIO11 SCLK", "eink", "e-ink CLK"),
    24: ("GPIO8 CE0", "eink", "e-ink CS"),
    25: ("GND", "pwr", ""),
    26: ("GPIO7 CE1", "free", ""),
    27: ("ID_SD", "free", "(do not use)"),
    28: ("ID_SC", "free", "(do not use)"),
    29: ("GPIO5", "btn", "PREV switch"),
    30: ("GND", "btn", "PREV switch"),
    31: ("GPIO6", "btn", "NEXT switch"),
    32: ("GPIO12", "free", ""),
    33: ("GPIO13", "free", ""),
    34: ("GND", "btn", "NEXT switch"),
    35: ("GPIO19", "free", ""),
    36: ("GPIO16", "free", ""),
    37: ("GPIO26", "free", ""),
    38: ("GPIO20", "free", ""),
    39: ("GND", "pwr", ""),
    40: ("GPIO21", "free", ""),
}

LEGEND = [
    ("eink", "Waveshare 2.13\" e-Paper HAT V4: plugs onto the header, nothing to wire"),
    ("gps", "BN-880 GPS: UART + power, solder to the pin tails under the Pi"),
    ("i2c", "I2C bus: BN-880 compass (0x0D / 0x1E) shares it with PiSugar (0x57, 0x68)"),
    ("btn", "PREV / NEXT 6x6 switches: GPIO to GND, internal pull-up, no resistor"),
    ("sugar", "PiSugar 3: pogo pins touch the header pads from below (5V, GND, I2C)"),
]


def font(name, size):
    try:
        return ImageFont.truetype(os.path.join(FONTS, name), size)
    except OSError:
        return ImageFont.load_default()


def draw(path):
    W, H = 1700, 2150
    img = Image.new("RGB", (W, H), "white")
    d = ImageDraw.Draw(img)
    big = font("DejaVuSansCondensed-Bold.ttf", 46)
    hb = font("DejaVuSansCondensed-Bold.ttf", 26)
    f = font("DejaVuSansMono.ttf", 24)
    fs = font("DejaVuSansMono.ttf", 21)
    fn = font("DejaVuSansCondensed-Bold.ttf", 17)

    d.text((60, 40), "WarWalker scanner wiring (Pi Zero 2 W header)", font=big, fill="black")
    d.text((60, 102), "Schematic view from the top. Pin 1 = square pad, at the SD-card end;",
           font=f, fill=(60, 60, 60))
    d.text((60, 134), "odd pins = row toward the middle of the board, even pins = board edge (5V).",
           font=f, fill=(60, 60, 60))

    # header block
    cx = W // 2
    top = 215
    pitch = 44
    hx0, hx1 = cx - 60, cx + 60
    d.rounded_rectangle([hx0 - 18, top - 26, hx1 + 18, top + 19 * pitch + 26], 14, fill=(30, 30, 30))
    for n in range(1, 41):
        row = (n - 1) // 2
        left = n % 2 == 1
        x = hx0 if left else hx1
        y = top + row * pitch
        label, sub, what = PINS[n]
        col = C[sub]
        r = 15
        if n == 1:
            d.rectangle([x - r, y - r, x + r, y + r], fill=col, outline="white", width=2)
        else:
            d.ellipse([x - r, y - r, x + r, y + r], fill=col, outline="white", width=2)
        num = str(n)
        tw = d.textlength(num, font=fn)
        d.text((x - tw / 2, y - 10), num, font=fn, fill="white")
        text_col = (150, 150, 150) if sub == "free" else "black"
        if left:
            lx = hx0 - 40
            t1 = label
            w1 = d.textlength(t1, font=hb)
            d.text((lx - w1, y - 15), t1, font=hb, fill=text_col if sub != "free" else (170, 170, 170))
            if what:
                w2 = d.textlength(what, font=fs)
                d.text((lx - w1 - 18 - w2, y - 12), what, font=fs, fill=col)
            if sub != "free":
                d.line([lx + 6, y, x - r - 2, y], fill=col, width=3)
        else:
            lx = hx1 + 40
            d.text((lx, y - 15), label, font=hb, fill=text_col if sub != "free" else (170, 170, 170))
            if what:
                w1 = d.textlength(label, font=hb)
                d.text((lx + w1 + 18, y - 12), what, font=fs, fill=col)
            if sub != "free":
                d.line([x + r + 2, y, lx - 6, y], fill=col, width=3)

    # legend
    ly = top + 20 * pitch + 50
    d.text((60, ly), "Legend", font=hb, fill="black")
    for i, (sub, text) in enumerate(LEGEND):
        y = ly + 48 + i * 40
        d.rounded_rectangle([60, y, 92, y + 26], 6, fill=C[sub])
        d.text((110, y), text, font=f, fill="black")

    # notes
    ny = ly + 48 + len(LEGEND) * 40 + 30
    notes = [
        "BN-880 wire colours vary by batch: go by the silkscreen (TX, RX, SDA, SCL, VCC, GND).",
        "Cross the UART: GPS TX -> Pi RXD (pin 10), GPS RX -> Pi TXD (pin 8).",
        "Power the BN-880 from 3.3 V (pin 17): its compass pull-ups go to its VCC, Pi I2C is 3.3 V only.",
        "Middle button = PiSugar custom button: two wires to the PiSugar pads named in the",
        "  case README (Wiring); the scanner reads it through pisugar-server, not a GPIO.",
        "Wi-Fi 6E stick: right-angle OTG pigtail into the Pi's USB port (inner one, not PWR).",
        "Pins changed? Edit button_prev_pin / button_next_pin in /etc/warwalker/scanner.json.",
    ]
    for i, t in enumerate(notes):
        d.text((60, ny + i * 34), t, font=fs, fill=(40, 40, 40))
    img = img.crop((0, 0, W, min(H, ny + len(notes) * 34 + 50)))
    img.save(path, optimize=True)
    return path


if __name__ == "__main__":
    print(draw(os.path.join(HERE, "wiring.png")))
