#!/usr/bin/env bash
# Build signed Android release APKs for a GitHub Release (and IzzyOnDroid).
#
#   tools/release-android.sh
#
# Needs android/keystore.properties (gitignored) pointing at the release
# keystore. Writes to dist/android/:
#   warwalker.apk                 universal, every CPU type
#   warwalker-arm64-v8a.apk       most phones
#   warwalker-armeabi-v7a.apk     older 32-bit phones
#   SHA256SUMS
# then prints the gh command that publishes them. It never publishes itself.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f android/keystore.properties ] || { echo "android/keystore.properties missing: release APKs would be unsigned" >&2; exit 1; }

version=$(sed -n 's/.*versionName = "\(.*\)".*/\1/p' android/app/build.gradle.kts | head -1)
(cd android && ./gradlew -q :app:assembleRelease)

out=android/app/build/outputs/apk/release
dist=dist/android
rm -rf "$dist" && mkdir -p "$dist"
cp "$out/app-universal-release.apk" "$dist/warwalker.apk"
cp "$out/app-arm64-v8a-release.apk" "$dist/warwalker-arm64-v8a.apk"
cp "$out/app-armeabi-v7a-release.apk" "$dist/warwalker-armeabi-v7a.apk"

apksigner=$(ls -d "${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
for apk in "$dist"/*.apk; do
  "$apksigner" verify "$apk"
  size=$(stat -f %z "$apk" 2>/dev/null || stat -c %s "$apk")
  printf '%-32s %6.1f MB\n' "$(basename "$apk")" "$(echo "$size / 1048576" | bc -l)"
done
(cd "$dist" && shasum -a 256 *.apk > SHA256SUMS && cat SHA256SUMS)

cat <<EOF

Publish (not a pre-release, so IzzyOnDroid picks it up):
  gh release create v$version $dist/*.apk $dist/SHA256SUMS -R dougray/war-walking-app --title "WarWalker Android $version" --generate-notes
EOF
