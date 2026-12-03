# Assembly order

Rule of thumb: **print the fit coupon first, and bench-test the electronics
before anything goes in the case.** A problem found on the bench costs five
minutes. The same problem found inside a screwed-shut case costs an evening.

Case files and the full case notes are in `print-designs/warwalker-scanner/`
(plates in `~/Desktop/warwalker-scanner/a1/`): PLA on Shockwave, Cool Plate
45 °C, part fan off for layers 1-3, no supports. Use PETG if it will live in
Texas sun.

## 0. While the parts ship: fit coupon

1. Print `1-fit-coupon` (33 min, 13 g): the window frame, the Pi pin plate, and
   one button block with its holder and cap.
2. When the parts arrive, check it as the case README says:
   - **Window frame**: lay the HAT face down. The panel should drop into the
     pocket, and the visible area should fill the window with no white edge.
     If not, set `aa_shift` / `panel_shift`.
   - **Pin plate**: the Pi drops over the 4 pins (58 x 23 mm) inside the
     fences. If it is tight, lower `clr` or raise `loose`.
   - **Button block**: a switch in the holder with the cap underneath should
     give one clean click and no wobble. Adjust `sw_body` / `sw_plunger` / `slide`.
3. Measure the 14 "dimensions to check" in the case README with a ruler (the
   PiSugar USB-C and button positions, the Wi-Fi stick, the OTG plug and so on),
   update `src/warwalker.scad`, and re-export.

## 1. Bench bring-up (no case yet)

1. Flash the card and install the software: [README.md](README.md) steps 1-6,
   with only the Pi + HAT + the Wi-Fi stick on the OTG pigtail, powered from
   the Pi's PWR port.
2. Solder the BN-880 wires to the pin tails under the Pi ([WIRING.md](WIRING.md)).
   Do the continuity check.
3. Tack the PREV / NEXT switches on loose wires for now (any two diagonal legs).
4. Screw the PiSugar 3 under the Pi with its own screws so the pogo pins touch
   the header pads. Wire the middle switch to its pads. Switch the battery on.
5. Outdoors, run `sudo warwalker-selftest` and fix every FAIL. You are done
   with the bench when the result is 0 FAIL.
6. Optional: walk a block with it in your hand and look at the CSV
   (README.md, "Getting the CSVs off").

## 2. Into the case

These are the case README's assembly steps:

1. Print `2-case` (2 h 56 m, 79 g for the A8000 bay) with the fit fixes applied.
   Check `dongle_model` in `src/warwalker.scad` matches the Wi-Fi stick you
   bought (`a8000`, `awus036axm` or `tylogy`) before you print.
2. Push the three caps into the bottom wall from inside (the dotted one goes in
   the middle). Press the switches into the holder's square lips with the legs
   through the holes, then solder the switch wires to their final length.
3. Slide the holder down the grooves in the bay divider and the right wall
   until it sits on the switches.
4. Board stack: PiSugar under the Pi (its screws), HAT on the header. The
   GPS and button wires are already on the pin tails.
5. Drop the stack in, screen up, ports toward the bay. Plug the OTG pigtail
   into the Pi's **USB** port (the inner one, not PWR). Run the cable up the
   column and over the divider, plug in the stick, and slide the stick into the
   bay, antenna end down. A8000: antenna panel folded flat, no cradle. ALFA
   AWUS036AXM: dipoles off, right-angle RP-SMA pigtails on, the two flat
   antennas stuck to the inside of the left wall first (case README).
6. Tape the BN-880 to its shelf, patch antenna **up**, against the left stop.
   The cable drops through the shelf window.
7. Screw on the back cover (its fences locate the PiSugar, and the 1 mm foam pad
   goes between the battery and the cover), then the bezel on the front. The
   bezel pocket holds the e-ink panel. Use 8x M2x6 self-tappers.
8. Thread a strap through the tab slot (27 x 4.5 mm), or screw on the optional
   strap clip (`3-strap-clip`, 2x M2x10).

## 3. Final check

```sh
ssh -t <user>@warwalker.local 'sudo warwalker-selftest'
```

Then calibrate the compass from the device: long-press the middle button →
**Calibrate** → turn the scanner through a slow figure-8 for 20 s.
