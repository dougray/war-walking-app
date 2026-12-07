# WarWalker: App Store listing (iOS 1.1, build 1)

Paste these into App Store Connect. Lengths were checked against Apple's limits
(name 30, subtitle 30, promotional text 170, description 4000, keywords 100).

## Name (30 max)

WarWalker

## Subtitle (30 max, 26 used)

Run tracker for wardriving

## Promotional text (170 max)

Turn your runs into a map of the airwaves. Track routes, find streets you haven't covered, and log Wi-Fi with an optional DIY scanner. Try the built-in demo scanner.

## Description (4000 max)

WarWalker is a run and walk tracker for wardrivers. It records your route, plans loops through streets you haven't covered yet, and, with an optional open-source scanner in your pocket, logs the Wi-Fi and Bluetooth networks you pass so you can add them to WiGLE, the community map of wireless networks.

WORKS ON ITS OWN
• GPS run tracking: time, distance, pace and splits, even with the phone locked.
• Live map on free OpenStreetMap maps, with offline map downloads.
• Route finder: loops of a chosen length through streets you haven't run yet.
• History of every run, with its map, stats and a plain-text run log.
• Share cards: your route's shape and stats as a picture, with the start and end hidden by default, plus a weekly goal and recap.
• Training analysis: fitness, fatigue and form, weekly volume, best efforts, heart-rate zones, a personal heatmap and segments. Everything is computed on your phone.
• Apple Health: saves runs as workouts with the route; reads steps and heart rate.
• Apple Watch companion: start and stop runs, see time, distance, pace, heart rate, network counts and your next turn, with haptic turn alerts.

ADD THE OPTIONAL SCANNER
iPhone apps can't scan for Wi-Fi networks, so WarWalker pairs over Bluetooth with a small do-it-yourself scanner built on a Raspberry Pi (build guide and code in the project repository). With it, WarWalker also:
• Shows networks live on a radar and a list as you move, by band (Wi-Fi 2.4, 5 and 6 GHz, and Bluetooth LE).
• Places each network on the map and keeps a searchable list of everything you've found.
• Counts networks that are new to you, with points and a daily streak.
• Writes a standard WigleWifi CSV you can share or upload.

No scanner yet? Settings > Scanner > Try a demo scanner connects a built-in simulated scanner that walks a made-up route with made-up networks. Demo runs are clearly marked Simulated and are never uploaded, saved to Apple Health or counted in your stats.

PASSIVE AND PRIVATE
• Listening only: the scanner records the names and signal strength that networks broadcast publicly. It never connects to, joins or attacks a network.
• No account, no ads, no analytics, no tracking. There is no WarWalker server.
• Your runs, routes and networks stay on your phone. Nothing leaves it unless you choose to upload a run to WiGLE or Strava, using your own free API keys, which are stored in the iOS Keychain.

OPTIONAL SERVICES (YOUR OWN KEYS)
• WiGLE: upload runs and see your WiGLE rank and totals. Needs a free WiGLE account and its API name and token.
• Strava: post runs with route and heart rate. Needs your own free Strava API app.

FREE AND OPEN SOURCE
WarWalker is free, with no in-app purchases, and is licensed under the GNU GPL v3 (or later). The iPhone and Watch apps, the Android app and the Raspberry Pi scanner are all at:
https://github.com/dougray/war-walking-app

Please respect local laws and people's privacy when you go wardriving.

## Keywords (100 max, 97 used; comma-separated, no spaces after commas)

wardriving,wigle,wifi,bluetooth,scanner,running,walking,gps,route,map,raspberry pi,strava,fitness

(The app name and category words are indexed already, so they are not repeated.)

## URLs

- Support URL: https://github.com/dougray/war-walking-app/issues
  (The repository README has no separate support page; issues is where users can ask.)
- Marketing URL (optional): https://github.com/dougray/war-walking-app
- Privacy policy URL: https://www.dugcanlift.com/war-walker/privacy/

## Category

- Primary: **Health & Fitness**. What every user does is run or walk: GPS tracking, training load, Apple Health workouts and an Apple Watch workout app. The Info.plist already declares `public.app-category.healthcare-fitness`, and runs without the scanner are fully useful.
- Secondary: **Navigation**. The route finder, live map with next-turn guidance (phone and watch) and offline maps. Utilities would also fit, but Navigation describes what non-scanner users get from it.

## Age rating questionnaire

Expected result: 4+ (lowest rating).

| Question | Answer |
|---|---|
| Parental controls / age assurance | None (no account, no age gate) |
| Unrestricted web access | **No**. The app has no in-app browser. Outbound links (WiGLE, Strava) open Safari; Strava sign-in uses the system ASWebAuthenticationSession for strava.com only. |
| User-generated content shared with others | No |
| Messaging or chat | No |
| Advertising | No |
| Violence, sexual content, nudity, profanity, horror, drugs, alcohol, tobacco | None |
| Gambling, simulated gambling, contests | None (points and streaks are not prizes) |
| Medical or treatment information | None |
| Health or wellness topics | Yes, mild: running and walking fitness tracking only (training load, heart-rate zones). Owner's call; answering Yes does not raise the rating above the minimum for fitness tracking. |
| Location | Not an age-rating question. The app uses location to record runs and place networks; it is not shared with other users. |

## App Privacy (nutrition label)

Matches the app's privacy manifest (ios/App/PrivacyInfo.xcprivacy). Apple counts
data as "collected" when it leaves the phone, and runs can go to the user's own
WiGLE and Strava accounts, so declare it rather than "Data Not Collected":

- **Tracking:** No.
- **Location > Precise Location:** collected; used for App Functionality; linked to the user (it goes to their own WiGLE / Strava account); not used for tracking.
- **Health & Fitness > Fitness:** collected; used for App Functionality; linked to the user (heart rate in runs posted to their own Strava); not used for tracking.
- Nothing else. There is no WarWalker server. Map tiles (OpenFreeMap) and street data (Overpass/OpenStreetMap) are fetched for the area on screen, without identifiers.

## Copyright

2026 WarWalker contributors

## What's New in This Version (1.1)

• Share a run card: the shape of your route and your stats as a picture. The first and last 150 m are hidden by default, so it doesn't show where you live.
• Weekly goal: pick a number of networks, track it on Profile and share a recap of your week.
• Quick routes: one tap for a 10, 30 or 60 minute loop through streets that are new to you.
• A short intro for first-time users.

## Other App Store Connect fields

- Price: Free. No in-app purchases.
- Export compliance: already answered in the build (`ITSAppUsesNonExemptEncryption = NO`; HTTPS only).
- Content rights: no third-party content beyond OpenStreetMap data (ODbL, credited in the map).
- Sign-in required for review: No (see review-notes.md).
- Screenshots: see `screenshots/` (iPhone 6.9" 1320x2868, Apple Watch 422x514).
