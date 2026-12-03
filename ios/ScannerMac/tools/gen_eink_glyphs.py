"""Generate ScannerMac/Sources/EinkGlyphs.swift from the Pi scanner's fonts.

The Mac stand-in draws its e-ink preview with the same pixels as the Pi, so
the glyphs come from the Pi's own fonts rendered by Pillow exactly the way
pi/warwalker_scanner/pages.py draws them (fontmode "1", no anti-aliasing):

* Spleen 6x12 / 8x16 / 5x8 bitmap strikes (BSD-2-Clause)
* DejaVu Sans Condensed Bold at every size the pages use (9...26 px), plus a
  2 px stroked (haloed) copy of N/E/S/W at 13 px for the compass rose.

Needs Pillow. Run from the repo root:

    python3 ios/ScannerMac/tools/gen_eink_glyphs.py [--check]

--check also re-composes test strings from the table and compares them with
Pillow's own rendering, pixel for pixel.
"""

import os
import random
import sys

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
FONT_DIR = os.path.join(ROOT, "pi", "warwalker_scanner", "fonts")
OUT = os.path.join(ROOT, "ios", "ScannerMac", "Sources", "EinkGlyphs.swift")

CHARS = [chr(c) for c in range(32, 127)] + ["°", "±", "·"]
COND_SIZES = range(9, 27)
STROKE_CHARS = "NESW"


def glyph_line(f, ch, stroke=0, anchor="ls"):
    m, (ox, oy) = f.getmask2(ch, "1", anchor=anchor, stroke_width=stroke)
    w, h = m.size
    pix = [[m.getpixel((x, y)) for x in range(w)] for y in range(h)]
    # trim empty borders to keep the table small
    rows = [y for y in range(h) if any(pix[y])]
    cols = [x for x in range(w) if any(pix[y][x] for y in range(h))]
    if not rows:
        return ox, oy, 0, 0, ""
    y0, y1, x0, x1 = rows[0], rows[-1], cols[0], cols[-1]
    bits = []
    for y in range(y0, y1 + 1):
        v = 0
        for x in range(x0, x1 + 1):
            if pix[y][x]:
                v |= 1 << (x - x0)
        bits.append("%x" % v)
    return ox + x0, oy + y0, x1 - x0 + 1, y1 - y0 + 1, ",".join(bits)


REF = "|"
_MEASURE = ImageDraw.Draw(Image.new("1", (4, 4)))
_MEASURE.fontmode = "1"


def ink_top(im, x0, x1):
    for y in range(im.size[1]):
        for x in range(x0, x1):
            if not im.getpixel((x, y)):
                return y
    return None


def glyph_tops(f, ch):
    """(B, T): B = the anchor box top above the baseline Pillow uses for this glyph alone;
    T = the glyph's real bitmap top above the baseline (relative to '|' = 100), measured in
    context. Pillow places glyph c of string s at -max(B) + max(T) - T(c) from the baseline."""
    b = -f.getbbox(ch, anchor="ls")[1]
    if not f.getbbox(ch)[2] or ch == " ":
        return b, -1000
    s = REF + "    " + ch
    im = Image.new("1", (int(f.getlength(s)) + 40, 80), 1)
    d = ImageDraw.Draw(im)
    d.fontmode = "1"
    d.text((10, 60), s, font=f, fill=0, anchor="ls")
    split = 10 + int(f.getlength(REF + "  "))
    tr, tc = ink_top(im, 0, split), ink_top(im, split, im.size[0])
    if tc is None:
        return b, -1000
    # bitmap strikes have blank rows above the ink: compare bitmap tops, not ink tops
    return b, 100 - ((tc - blank_rows(f, ch)) - (tr - blank_rows(f, REF)))


def blank_rows(f, ch):
    """Blank rows above the ink when ch is drawn alone (0 for outline fonts)."""
    return glyph_line(f, ch)[1] - f.getbbox(ch, anchor="ls")[1]


def anchor_shift(f, anchor):
    """Rows the baseline sits below (x, y) for a vertical anchor ('la' top, 'lm' middle)."""
    tops = []
    for a in ("ls", anchor):
        im = Image.new("1", (60, 80), 1)
        d = ImageDraw.Draw(im)
        d.fontmode = "1"
        d.text((10, 40), "N", font=f, fill=0, anchor=a)
        tops.append(ink_top(im, 0, 60))
    return tops[1] - tops[0]


def font_block(name, f, chars, stroke=0, kern=True):
    lines = ["%s %d %d" % (name, anchor_shift(f, "la"), anchor_shift(f, "lm"))]
    for ch in chars:
        adv = int(round(f.getlength(ch) * 64))
        ox, oy, w, h, bits = glyph_line(f, ch, stroke)
        b, t = glyph_tops(f, ch) if not stroke else (-oy, -oy)
        r = oy + b if w else 0
        bl, _, br, _ = _MEASURE.textbbox((0, 0), ch, font=f, stroke_width=stroke)
        lines.append("g %d %d %d %d %d %d %d %d %d %d %s" % (ord(ch), adv, ox, r, b, t, bl, br, w, h, bits or "-"))
    if kern:
        printable = [c for c in chars if c != " "]
        for a in printable:
            la = f.getlength(a)
            for b in printable:
                k = int(round((f.getlength(a + b) - la - f.getlength(b)) * 64))
                if k:
                    lines.append("k %d %d %d" % (ord(a), ord(b), k))
    return "\n".join(lines)


def fonts():
    out = []
    px = {"px": ("spleen-6x12.otb", 12), "px8": ("spleen-8x16.otb", 16), "px5": ("spleen-5x8.otb", 8)}
    for name, (fn, size) in px.items():
        f = ImageFont.truetype(os.path.join(FONT_DIR, fn), size)
        out.append((name, f, 0))
    for size in COND_SIZES:
        f = ImageFont.truetype(os.path.join(FONT_DIR, "DejaVuSansCondensed-Bold.ttf"), size)
        out.append(("cond%d" % size, f, 0))
    f13 = ImageFont.truetype(os.path.join(FONT_DIR, "DejaVuSansCondensed-Bold.ttf"), 13)
    out.append(("cond13s2", f13, 2))
    return out


def generate():
    blocks = []
    for name, f, stroke in fonts():
        chars = STROKE_CHARS if stroke else CHARS
        blocks.append(font_block(name, f, chars, stroke, kern=not stroke))
    data = "\n".join(blocks)
    swift = (
        "// GENERATED by ios/ScannerMac/tools/gen_eink_glyphs.py -- do not edit.\n"
        "//\n"
        "// Glyph bitmaps of the Pi scanner's e-ink fonts, rendered by Pillow exactly\n"
        "// as pi/warwalker_scanner/pages.py draws them (1-bit, no anti-aliasing):\n"
        "// Spleen 6x12 / 8x16 / 5x8 (BSD-2-Clause, Frederic Cambus) and DejaVu Sans\n"
        "// Condensed Bold (Bitstream Vera / DejaVu license). See pi/warwalker_scanner/fonts/.\n"
        "//\n"
        "// Format: a font line \"name <baseline shift for anchor top> <... for anchor middle>\", then\n"
        "//   g <codepoint> <advance 1/64 px> <ink x> <blank rows r> <box top B> <bitmap top T> <box left> <box right>\n"
        "//     <w> <h>\n"
        "//     <rows: hex, bit 0 = left>  (box = Pillow's textbbox of the glyph alone)\n"
        "//   (ink x relative to the pen; glyph c of string s has its ink -max(B) + max(T) - T(c) + r(c) rows\n"
        "//   from the baseline)\n"
        "//   k <left> <right> <kerning 1/64 px>\n\n"
        "enum EinkGlyphData {\n"
        "    static let table = #\"\"\"\n" + data + "\n\"\"\"#\n}\n"
    )
    with open(OUT, "w") as fh:
        fh.write(swift)
    print("wrote", OUT, len(swift), "bytes")


# ---------------------------------------------------------------- check

def emulate(f, s, x, y, anchor, size):
    """Compose s from per-glyph masks the way EinkRaster.text does."""
    im = Image.new("1", size, 1)
    asc, desc = f.getmetrics()
    advs = [int(round(f.getlength(c) * 64)) for c in s]
    kerns = [int(round((f.getlength(a + b) - f.getlength(a) - f.getlength(b)) * 64)) for a, b in zip(s, s[1:])]
    total = sum(advs) + sum(kerns)
    ix, iy = int(x), int(y)
    fx, fy = x - ix, y - iy
    # horizontal anchor (26.6)
    if anchor[0] == "l":
        sx = 0
    elif anchor[0] == "m":
        sx = -((total // 2 + 32) // 64) * 64
    else:
        sx = -total
    if anchor[1] == "s":
        sy = 0
    else:
        sy = anchor_shift(f, "l" + anchor[1])
    pen = sx + int(fx * 64)
    dy = 1 if fy > 0.5 else 0
    px = im.load()
    tops = [glyph_tops(f, c) for c in s]
    bmax, tmax = max(b for b, _ in tops), max(t for _, t in tops)
    for i, c in enumerate(s):
        ox, oy, w, h, bits = glyph_line(f, c)
        gx = ix + ((pen + 32) >> 6) + ox
        gy = iy + sy + dy - bmax + tmax - tops[i][1] + (blank_rows(f, c) if w else 0)
        if bits:
            for r, row in enumerate(bits.split(",")):
                v = int(row, 16)
                for k in range(w):
                    if v >> k & 1:
                        X, Y = gx + k, gy + r
                        if 0 <= X < size[0] and 0 <= Y < size[1]:
                            px[X, Y] = 0
        pen += advs[i] + (kerns[i] if i < len(kerns) else 0)
    return im


def check():
    random.seed(4)
    words = ["412", "3.41", "24:17", "5'52\"", "152", "162", "312°", "+38", "71%", "358", "54", "120", "NO FIX",
             "312° NW", "---°", "WARWALKER", "0.00", "0:00", "--", "12%", "06:05", "no route", "14s", "1203",
             "AV", "Te", "W", "N", "Elm St", "±4m", "S", "E"]
    bad = 0
    for size in COND_SIZES:
        f = ImageFont.truetype(os.path.join(FONT_DIR, "DejaVuSansCondensed-Bold.ttf"), size)
        for s in words:
            for anchor in ("ls", "ms", "mm"):
                x, y = 40, 40  # pages draw big text at whole pixels (cardinals: see EinkRaster)
                ref = Image.new("1", (200, 80), 1)
                d = ImageDraw.Draw(ref)
                d.fontmode = "1"
                d.text((x, y), s, font=f, fill=0, anchor=anchor)
                em = emulate(f, s, x, y, anchor, (200, 80))
                if ref.tobytes() != em.tobytes():
                    bad += 1
                    if bad < 15:
                        print("MISMATCH", size, repr(s), anchor, x, y)
    for fn, size in (("spleen-6x12.otb", 12), ("spleen-8x16.otb", 16), ("spleen-5x8.otb", 8)):
        f = ImageFont.truetype(os.path.join(FONT_DIR, fn), size)
        for s in words + ["POSITION", "N 30°16.742'", "W097°44.318'", "LAST SCAN", "3D FIX ±4m·9/11", "gjpqy"]:
            ref = Image.new("1", (200, 80), 1)
            d = ImageDraw.Draw(ref)
            d.fontmode = "1"
            d.text((40, 30), s, font=f, fill=0, anchor="la")
            if ref.tobytes() != emulate(f, s, 40, 30, "la", (200, 80)).tobytes():
                bad += 1
                print("MISMATCH", fn, repr(s))
    print("text check:", "OK" if not bad else "%d mismatches" % bad)


if __name__ == "__main__":
    generate()
    if "--check" in sys.argv:
        check()
