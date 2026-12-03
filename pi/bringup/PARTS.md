# Parts list

Prices and stock are US retail, checked 2026-11-10. Nothing has been bought.
Prices marked *est.* came from search results, not a live product page.
Stock changes daily, so check the link before you order.
Sizes and the "why" for each part come from the case README
(`print-designs/warwalker-scanner/README.md`).

| Qty | Part | Price | Where (stock on 11-10) | Notes |
|---|---|---|---|---|
| 1 | **Raspberry Pi Zero 2 WH Starter Kit** (header soldered) | $89.95 | [CanaKit](https://www.canakit.com/raspberry-pi-zero-2-w.html), PI-Z2WH-STR32-C4-BLK: **Add to Cart** | The only in-stock Zero 2 from an approved US reseller. The board alone is sold out everywhere (see below). The kit adds a 32 GB microSD, power supply, case, heatsink, OTG cable and mini-HDMI adapter, so skip the microSD line. Its OTG cable is straight, not the right-angle one the case needs. |
| or 1 | Raspberry Pi Zero 2 WH Kit (Seeed Studio) | $73.99 | [Amazon, sold by Seeed Studio Official](https://www.amazon.com/dp/B0DRRDJKDV): in stock, but delivery Dec 2-14 | Cheaper, slower. No microSD in it. |
| 1 | **Wi-Fi 6E USB stick: NETGEAR Nighthawk A8000** (MT7921AU, internal antennas) | $59.99 | [netgear.com](https://www.netgear.com/home/wifi/adapters/a8000/): Add To Cart, "get it by Nov 13" | 93.0 x 31.4 x 14.45 mm (NETGEAR). The case default (`dongle_model = "a8000"`), so the case is 61 x 128 x 37 mm. Linux driver `mt7921u`; its USB ID `0846:9060` has been in the kernel since 6.4, so Raspberry Pi OS (kernel 6.12) is plug and play. Leave the cradle in the box. Amazon's $59.00 listing (B0B94R78N7) was "Amazon Resale" (used) on 11-10. |
| or 1 | Wi-Fi 6E USB stick: ALFA AWUS036AXM (MT7921AUN) | $43.95 | [Amazon, sold by The Orange Club](https://www.amazon.com/dp/B0C7VLCK7V): in stock | 87.4 x 28.5 x 12 mm (ALFA). USB ID `0e8d:7961`. Two RP-SMA dipoles that don't fit in the case: needs the two extra lines below and `dongle_model = "awus036axm"` (case 60 x 137 x 34 mm). |
| (2) | *AXM only:* right-angle RP-SMA male to u.FL (or MHF4) pigtail, ~10 cm | $8-10 the pair *est.* | Amazon / eBay | Match the antenna's connector (u.FL = MHF1, or MHF4). |
| (2) | *AXM only:* flat adhesive 2.4/5/6 GHz FPC antenna (Wi-Fi 6E, "AX210" type), ~45 x 10 mm | $8-12 the pair *est.* | Amazon / eBay | Must list 6 GHz (5.9-7.1 GHz). Stuck to the inside of the case's left wall. |
| 1 | **BN-880** GPS + compass (u-blox M8, QMC5883L or HMC5883L) | $20-30 *est.* | RaceDayQuads (RDQ BN-880), drone shops, Amazon | The compass chip varies by batch. The scanner handles both. Listed at 28 x 28 x 10 mm. Power it from **3.3 V** ([WIRING.md](WIRING.md)). |
| 1 | **PiSugar 3**, 1200 mAh, for Pi Zero | $39.99 | PiSugar's Tindie store, Amazon (PiSugar store) | Must be the **3**, not PiSugar 2 or S. Choose US in Tindie's shipping drop-down. |
| 1 | **Waveshare 2.13" e-Paper HAT V4** (250x122, black/white) | $14.99 + shipping | waveshare.com (SKU 12915) | Not the "HAT+", and not the red or yellow (B/C) versions. The board says **V4** next to the connector. |
| 1 | Micro-USB **right-angle** male to USB-A female OTG cable, **15 cm** | $5-10 *est.* | MODDIY, StarTech UUSBOTGRA, Amazon | The plug must turn so the cable runs toward the Pi's SD-card end. Check the photo, because sellers name the angle differently. 15 cm, not 10: the bay for the A8000 or ALFA is longer. |
| 1 pack | 6 x 6 x 5 mm through-hole tactile switches (need 3) | $2.50 | Adafruit #367, Mouser 485-367 | The common 4-leg type. A different height needs `sw_body` / `sw_plunger` changed in the case. |
| 1 kit | M2 pan-head self-tapping screws: **8x M2x6** (+ 2x M2x10 for the strap clip) | $8-12 *est.* | Amazon / eBay assortments | Check the kit really is M2 and includes 6 mm and 10 mm. |
| 1 | microSD 32 GB, A1 (SanDisk Ultra / Samsung EVO Select) | $7-10 *est.* | Amazon (sold by Amazon), Walmart, Best Buy | **Skip it with the CanaKit kit** (one is included). Fakes are common from third-party sellers. |
| 1 | 28-30 AWG silicone stranded wire, 2+ colours | $7-13 *est.* | Jameco (Adafruit 30 AWG spools, min 2), Amazon kits | 22 AWG is too thick for the 3.5 mm gap under the Pi. |
| | Double-sided foam tape, 1 mm foam pad | on hand | | GPS onto its shelf, pad behind the battery |

Assumed on hand: soldering iron, USB-C cable + charger, the PLA for the case
(~100 g with the coupon and clip), a Mac with Raspberry Pi Imager, a phone.

## Total

Recommended build: CanaKit kit + NETGEAR A8000 (no separate microSD).

| | Low | Typical |
|---|---|---|
| Parts | ~$247 | ~$260 |
| Shipping from 4-5 stores *est.* | ~$10 | ~$25 |
| **All in** | **~$257** | **~$285** |

The Seeed kit + ALFA AWUS036AXM route (with pigtails, flat antennas and a
microSD) comes to about the same, ~$238-258 before shipping, but ships in
December and makes the case 9 mm taller. Either way it is about $65-80 more
than the earlier list, because the bare board ($15-21) and the Tylogy stick
are gone.

## Pi Zero 2 W stock, 2026-11-10

| Store | Item | Price | Stock |
|---|---|---|---|
| CanaKit | Zero 2 WH Starter Kit (PI-Z2WH-STR32-C4-BLK) | $89.95 | **In stock** (Add to Cart) |
| Amazon (Seeed Studio Official) | Zero 2 WH Kit | $73.99 | In stock, delivery Dec 2-14 |
| Amazon (third-party) | Zero 2 W board | $85.00 | In stock, about 5x list. Avoid. |
| Digi-Key | SC1176 board | $15.00 | **0**: 400 due 2027-03-22 (rpilocator still says "Yes"; it is stale) |
| CanaKit | board / WH board / other kits | $16.35 / $19.60 / $64.95-99.95 | Sold out |
| Adafruit | #5291 W / #6008 WH | $19.05 / $19.80 | Out of stock |
| PiShop.us | W / WH | $17.25 / $20.75 | Out of stock |
| SparkFun | Zero 2 W | $19 | Out of stock |
| Vilros | board, WH board and all 6 kits | $17.43-59.99 | Sold out |
| Pimoroni, The Pi Hut (UK, ship to US) | W / WH | | Sold out |
| Micro Center | Zero 2 W / WH | | Not checked: the site's bot check blocked it. Check your store. |

**Fallbacks if both kits go:**

- **Raspberry Pi Zero WH** (the original Zero W with header): Adafruit #3708,
  $16.00, **in stock** on 11-10 (Zero W #3400, $15.00, also in stock). Same
  board size, holes, header and port positions, so the case, the e-ink HAT and
  the PiSugar 3 all fit unchanged, and the MT7921AU stick works on its USB 2.0
  port. But it is a single-core ARMv6 chip: it needs **Raspberry Pi OS Lite
  32-bit**, not the 64-bit image `install.sh` targets, and the scanner has never
  run on it. Expect slow installs and a slower screen. A stopgap, not the plan.
- **Radxa Zero 3W / Orange Pi Zero 2W**: not recommended. Same 65 x 30 mm size,
  but USB-C ports in different places (the case's plug column and OTG pigtail
  don't line up), no Raspberry Pi OS, and the Waveshare driver, PiSugar server
  and GPIO button code would all need porting and retesting.

## Wi-Fi 6E stick: why these two

The MediaTek MT7921AU (`mt7921u`) is the 6E USB chip with a stable in-kernel
driver on the Raspberry Pi OS kernel (6.12). Realtek's 6E USB chips (RTL8832CU /
8852CU, e.g. TP-Link TX50UH) are not supported in that kernel. Evidence for each
stick: morrownr's Linux USB Wi-Fi list (github.com/morrownr/USB-WiFi), which
lists the A8000, ALFA AWUS036AXML, EDUP EP-AX1672, Panda PAU0F, BrosTrend AX9L
and TP-Link TXE50UH as `mt7921u` adapters. The AWUS036AXM is not on that list
itself, but it is the same MT7921AUN chip with the standard `0e8d:7961` ID
(TechInfoDepot), which the driver has matched since kernel 5.18.

| Stick | Body | Antennas | In stock 11-10 | Notes |
|---|---|---|---|---|
| **NETGEAR A8000** | 93.0 x 31.4 x 14.45 mm | internal | netgear.com $59.99 | Pick: nothing to add, fits the bay as is. The only in-stock 6E stick with internal antennas from a US seller. ID `0846:9060` (the self test accepts it). No public review confirms 6 GHz on Linux for this stick yet (same chip and driver as the others). |
| ALFA AWUS036AXM | 87.4 x 28.5 x 12 mm | 2x RP-SMA | Amazon $43.95 | Runner-up. Cheaper and the self test passes as is, but needs pigtails + flat antennas and a 9 mm taller case. |
| Tylogy TYMT7921UC | 64.7 x 20.9 x 11.4 mm | internal | **sold out, no US seller** | Smallest. Case preset `tylogy` kept in case it comes back. |
| EDUP EP-AX1672, Panda PAU0F, BrosTrend AX9L | not published | external / fold-out | Amazon $27-32 | Proven on Linux, but antennas stick out and no body size to design to. |

For 6 GHz scanning, set the Wi-Fi country (`raspi-config` or
`iw reg set US`). In the US the 6 GHz channels are passive-scan only, which is
all the scanner needs.

## Buying risks (as of 2026-11-10)

1. **Pi Zero 2 W bare boards are out of stock** at every US reseller checked.
   The CanaKit WH kit is the one in stock today. Digi-Key expects 400 on
   2027-03-22. Set restock alerts anyway.
2. **Decide the Wi-Fi stick before you print the case.** The bay, the case height
   and depth all follow `dongle_model`. Print with the preset of the stick in
   your hand, and measure it first (case README, "Dimensions to check" #10).
3. **NETGEAR A8000 ID**: `0846:9060` is not the MediaTek default. The kernel has
   it; the self test (`selftest.sh`) does not yet.
4. **BN-880 compass chip** varies (QMC5883L at 0x0D or HMC5883L at 0x1E). Both
   work. The self test tells you which one you got.
5. **PiSugar 3 on Tindie**: US shipping not confirmed. Amazon has listed it at
   the same price.

Sources checked 2026-11-10: canakit.com (Zero 2 W page), amazon.com (Zero 2 W
search, B0DRRDJKDV, B0B94R78N7, B0C7VLCK7V, B0CZ82RM5L, B0D972VY9B,
B0F6MY7H62), digikey.com (SC1176), rpilocator.com (US, Zero 2), adafruit.com
(5291, 6008, 3400, 3708), pishop.us, sparkfun.com, vilros.com, Pimoroni and The
Pi Hut (Zero 2 W), netgear.com (A8000), alfa.com.tw (AWUS036AXM),
github.com/morrownr/USB-WiFi (in-kernel adapter list), tylogy.com (earlier),
waveshare.com, tindie.com (PiSugar 3). Micro Center could not be checked.
