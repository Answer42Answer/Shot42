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
oss_base="https://answer42.oss-cn-shanghai.aliyuncs.com/shot42"
account="studio.safeshot.mac.updates"
tools=$(find .build/artifacts -type d -name Sparkle -depth 2 | head -1)
if [[ -z "$tools" ]]; then echo 'Run swift package resolve first.' >&2; exit 1; fi
tools="$tools/bin"
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$(plutil -extract SUPublicEDKey raw Resources/Info.plist)" ]] ||
  { echo "No matching update key in this Keychain" >&2; exit 1; }
stage=$(mktemp -d "$PWD/.build/delivery.XXXXXXXX")
mkdir "$stage/feed" "$stage/oss_feed" "$stage/oss" "$stage/Casks" "$stage/docs"
cp "$1" "$stage/feed/$archive"
cp "$2" "$stage/feed/${archive%.dmg}.txt"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --embed-release-notes \
  --download-url-prefix "$repo/releases/download/v$version/" "$stage/feed"
xml="$stage/feed/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$xml"
field() { xmllint --xpath "string($1)" "$2"; }
item='/rss/channel/item'
[[ "$(field "/rss/channel/*[local-name()='bundleIdentifier']" "$xml")" == 'studio.safeshot.mac' ]]
[[ "$(field "$item/*[local-name()='version']" "$xml")" == "$build" ]]
[[ "$(field "$item/*[local-name()='shortVersionString']" "$xml")" == "$version" ]]
[[ "$(field "$item/enclosure/@url" "$xml")" == "$repo/releases/download/v$version/$archive" ]]
[[ "$(field "$item/enclosure/@length" "$xml")" == "$(stat -f %z "$1")" ]]
sig=$(field "$item/enclosure/@*[local-name()='edSignature']" "$xml")
"$tools/sign_update" --account "$account" --verify "$1" "$sig"
cp "$xml" "$stage/appcast.xml"
cp "$xml" "$stage/docs/appcast.xml"
touch "$stage/docs/.nojekyll"

# Generate a matching EdDSA-signed appcast for the Aliyun OSS fallback mirror.
cp "$1" "$stage/oss_feed/$archive"
cp "$2" "$stage/oss_feed/${archive%.dmg}.txt"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --embed-release-notes \
  --download-url-prefix "$oss_base/" "$stage/oss_feed"
oss_xml="$stage/oss_feed/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$oss_xml"
[[ "$(field "/rss/channel/*[local-name()='bundleIdentifier']" "$oss_xml")" == 'studio.safeshot.mac' ]]
[[ "$(field "$item/*[local-name()='version']" "$oss_xml")" == "$build" ]]
[[ "$(field "$item/*[local-name()='shortVersionString']" "$oss_xml")" == "$version" ]]
[[ "$(field "$item/enclosure/@url" "$oss_xml")" == "$oss_base/$archive" ]]
[[ "$(field "$item/enclosure/@length" "$oss_xml")" == "$(stat -f %z "$1")" ]]
oss_sig=$(field "$item/enclosure/@*[local-name()='edSignature']" "$oss_xml")
"$tools/sign_update" --account "$account" --verify "$1" "$oss_sig"
cp "$oss_xml" "$stage/oss/appcast.xml"

digest=$(shasum -a 256 "$1" | awk '{print $1}')
cat > "$stage/Casks/shot42.rb" <<EOF
cask "shot42" do
  version "$version"
  sha256 "$digest"

  if ENV["HOMEBREW_SHOT42_MIRROR"] == "oss"
    url "$oss_base/Shot42-#{version}-macOS-arm64.dmg",
        verified: "answer42.oss-cn-shanghai.aliyuncs.com/shot42/"
  else
    url "$repo/releases/download/v#{version}/Shot42-#{version}-macOS-arm64.dmg"
  end
  name "Shot42"
  desc "Capture, stitch, annotate and redact screenshots and screen recordings"
  homepage "https://github.com/Answer42Answer/Shot42"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Shot42.app"
end
EOF
echo "Verified appcast.xml, oss/appcast.xml and generated Casks/shot42.rb in $stage"
