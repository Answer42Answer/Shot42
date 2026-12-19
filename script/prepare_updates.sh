#!/bin/bash
# Render a signed feed and Homebrew cask into a fresh staging directory.
# Upload the corresponding DMG to the public Release before publishing these two files.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 2 && -f "$1" && -s "$2" ]] || {
  echo "Usage: $0 path/to/Shot42-VERSION-macOS-arm64.dmg notes.txt" >&2; exit 2
}
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
build=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]]
archive="Shot42-$version-macOS-arm64.dmg"
[[ "$(basename "$1")" == "$archive" ]]
repo="https://github.com/Answer42Answer/homebrew-shot42"
account="studio.safeshot.mac.updates"
tools=$(find .build/artifacts -type d -name Sparkle -depth 2 | head -1)
if [[ -z "$tools" ]]; then echo 'Run swift package resolve first.' >&2; exit 1; fi
tools="$tools/bin"
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$(plutil -extract SUPublicEDKey raw Resources/Info.plist)" ]] ||
  { echo "No matching update key in this Keychain" >&2; exit 1; }
stage=$(mktemp -d "$PWD/.build/delivery.XXXXXXXX")
mkdir "$stage/feed" "$stage/Casks" "$stage/docs"
cp "$1" "$stage/feed/$archive"
cp "$2" "$stage/feed/${archive%.dmg}.txt"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --embed-release-notes \
  --download-url-prefix "$repo/releases/download/v$version/" "$stage/feed"
xml="$stage/feed/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$xml"
field() { xmllint --xpath "string($1)" "$xml"; }
item='/rss/channel/item'
[[ "$(field "/rss/channel/*[local-name()='bundleIdentifier']")" == 'studio.safeshot.mac' ]]
[[ "$(field "$item/*[local-name()='version']")" == "$build" ]]
[[ "$(field "$item/*[local-name()='shortVersionString']")" == "$version" ]]
[[ "$(field "$item/enclosure/@url")" == "$repo/releases/download/v$version/$archive" ]]
[[ "$(field "$item/enclosure/@length")" == "$(stat -f %z "$1")" ]]
sig=$(field "$item/enclosure/@*[local-name()='edSignature']")
"$tools/sign_update" --account "$account" --verify "$1" "$sig"
cp "$xml" "$stage/appcast.xml"
cp "$xml" "$stage/docs/appcast.xml"
touch "$stage/docs/.nojekyll"
digest=$(shasum -a 256 "$1" | awk '{print $1}')
cat > "$stage/Casks/shot42.rb" <<EOF
cask "shot42" do
  version "$version"
  sha256 "$digest"

  url "$repo/releases/download/v#{version}/Shot42-#{version}-macOS-arm64.dmg"
  name "Shot42"
  desc "Capture, stitch, annotate and redact screenshots and screen recordings"
  homepage "$repo"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Shot42.app"
end
EOF
echo "Verified appcast.xml and generated Casks/shot42.rb in $stage"
