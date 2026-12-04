# App Review notes (paste into App Store Connect > App Review Information > Notes)

Sign-in required: No. There are no accounts in WarWalker. Leave the demo account fields empty.

---

WarWalker is a run and walk tracker. It records GPS runs, plans routes through streets you haven't covered, analyses training, saves workouts to Apple Health and has an Apple Watch companion. All of this works with no extra hardware.

OPTIONAL SCANNER ACCESSORY
iOS apps cannot scan for Wi-Fi networks. To log nearby Wi-Fi and Bluetooth networks, WarWalker pairs over Bluetooth LE with an optional do-it-yourself scanner: a Raspberry Pi running our open-source scanner software. It is not sold by us; anyone can build it from the instructions at:
https://github.com/dougray/war-walking-app/blob/main/pi/README.md

HOW TO REVIEW THE SCANNER FEATURES WITHOUT THE HARDWARE
1. Open Settings (last tab) > Scanner > "Try a demo scanner".
2. Open Run (first tab). A banner says "Demo scanner: made-up networks". Tap "Start run".
3. Within a few seconds made-up networks show on the radar, the live map and the network list, and your position walks a made-up route in Austin, Texas, so the map moves even indoors.
4. Tap "Stop run" to see the summary. Demo runs are marked "Simulated": they are never uploaded to WiGLE or Strava, never saved to Apple Health and never counted in streaks or points. "Stop demo" (on the banner or in Settings) disconnects it.
The demo scanner uses the same Bluetooth protocol messages as the real scanner, built into the app.

OPTIONAL SERVICES
WiGLE (wigle.net) uploads and Strava uploads are optional and need the user's own free API keys, entered in Settings. Nothing is uploaded without them. There is no WarWalker server.

PASSIVE ONLY
The scanner only listens to the names and signal strength that networks broadcast publicly. It never connects to, joins, deauthenticates or attacks any network, and the app has no such feature.

WHY EACH PERMISSION IS REQUESTED
- Location (While Using, and Always if the user agrees): records the run's route and places the networks found. Always keeps the route recording when a run is started from the Apple Watch or continues while the phone is locked in a pocket. Location is only used while a run is going (and to center the map), and stays on the phone.
- Bluetooth: connects to the user's own scanner. Not needed for the demo scanner.
- Apple Health (read): steps for the run's time window (points need verified steps) and heart rate for training charts and Strava. (Write): saves runs as workouts with distance and route.
- Motion & Fitness: shows a live step count during a run.
- Apple Watch app: Health access for heart rate and to save the workout it records.
