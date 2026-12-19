#!/bin/bash
# Exercise Sparkle in a fresh copy, using the actual packaged helpers and a
# test-only user driver. This never writes to an installed application.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 2 && -d "$1" && "$1" == */Shot42.app && "$2" =~ ^(current|upgrade)$ ]] ||
  { echo "Usage: $0 path/to/Shot42.app current|upgrade" >&2; exit 2; }
# Sparkle replaces the test host itself. Keep it outside Documents/Desktop
# so a test never requires granting the installer access to personal files.
dir=$(mktemp -d "/private/tmp/shot42-update.XXXXXXXX")
app="$dir/Shot42.app"
info="$app/Contents/Info.plist"
ditto "$1" "$app"
cmp Resources/Info.plist "$info"
version=$(plutil -extract CFBundleShortVersionString raw "$info")
build=$(plutil -extract CFBundleVersion raw "$info")
[[ "$build" =~ ^[0-9]+$ && "$build" -gt 1 ]]
plutil -insert Shot42ExpectedBuild -string "$build" "$info"
plutil -insert Shot42ExpectedURL -string "https://github.com/Answer42Answer/homebrew-shot42/releases/download/v$version/Shot42-$version-macOS-arm64.dmg" "$info"
if [[ $2 == upgrade ]]; then
  plutil -replace CFBundleVersion -string "$((build - 1))" "$info"
  plutil -replace CFBundleShortVersionString -string 0.0.0 "$info"
fi
if [[ -n "${SHOT42_LOCAL_FEED:-}" && $2 == current ]]; then
  mkdir "$dir/local"
  cp "$SHOT42_LOCAL_FEED" "$dir/local/appcast.xml"
  python3 -m http.server 49142 --bind 127.0.0.1 --directory "$dir/local" &
  server=$!
  trap 'kill "$server" 2>/dev/null || true' EXIT
  plutil -replace SUFeedURL -string "http://127.0.0.1:49142/appcast.xml" "$info"
fi
host="$app/Contents/MacOS/Shot42"
xcrun clang -fobjc-arc -framework AppKit -framework Sparkle -F "$app/Contents/Frameworks" \
  -Wl,-rpath,@executable_path/../Frameworks script/update_probe.m -o "$host"
identity=-
if codesign -dv "$1" 2>&1 | grep '^TeamIdentifier=[A-Z0-9]' >/dev/null; then
  read -r identity < .safeshot-signing
fi
codesign --force --sign "$identity" --identifier studio.safeshot.mac "$app"
codesign --verify --deep --strict "$app"
echo "Isolated probe: $app"
"$host" -SUEnableAutomaticChecks NO
[[ "$2" == upgrade ]] || exit 0
for ((i=0; i<60; i++)); do
  if cmp -s Resources/Info.plist "$info" && ps -axww -o comm= | grep -Fx "$host" >/dev/null; then
    codesign --verify --deep --strict "$app"
    cmp "$host" "$1/Contents/MacOS/Shot42"
    echo "Verified update to $version ($build) and relaunch in $dir"
    exit 0
  fi
  sleep 1
done
echo "Could not verify installation and relaunch" >&2
exit 1
