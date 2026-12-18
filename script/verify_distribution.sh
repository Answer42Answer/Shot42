#!/bin/bash
# Check the exact download and a drag-installed copy, without launching them.
set -euo pipefail
if [[ $# != 1 || ! -f "$1" ]]; then echo "Usage: $0 file.dmg" >&2; exit 2; fi
dmg=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cd "$(dirname "$0")/.."
req='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
hdiutil verify -quiet "$dmg"
codesign --verify --strict -R "=$req and identifier \"studio.safeshot.mac.dmg\"" "$dmg"
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
mkdir -p .build
work=$(mktemp -d "$PWD/.build/install.XXXXXXXX")
mount="$work/volume"
mkdir "$mount"
attached=false
cleanup() {
  if [[ "$attached" == true ]]; then hdiutil detach -quiet "$mount" || return; fi
  if [[ "$work" == "$PWD"/.build/install.* ]]; then rm -rf "$work"; fi
}
trap cleanup EXIT
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$dmg"
attached=true
[[ -L "$mount/Applications" && "$(readlink "$mount/Applications")" == /Applications ]]
app="$work/Safe Shot.app"
ditto "$mount/Safe Shot.app" "$app"
hdiutil detach -quiet "$mount"
attached=false
cmp Resources/Info.plist "$app/Contents/Info.plist"
codesign --verify --strict --deep -R "=$req and identifier \"studio.safeshot.mac\"" "$app"
team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
app_team=$(team "$app")
[[ -n "$app_team" && "$app_team" == "$(team "$dmg")" ]]
xcrun swift script/verify_signature.swift "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"
xcrun syspolicy_check distribution "$app"
echo "已通过 DMG 和安装副本的 Developer ID、Apple 公证票据及系统分发检查。"
shasum -a 256 "$dmg"
