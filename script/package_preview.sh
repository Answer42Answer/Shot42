#!/bin/bash
# Isolated pre-release builds. An Apple Development certificate is public
# metadata, so using it requires explicit opt-in.
set -euo pipefail
cd "$(dirname "$0")/.."
identity=-
case "${1:-}" in
  --development)
    identity=${SAFE_SHOT_SIGN_IDENTITY:-}
    if [[ -z "$identity" && -f .safeshot-signing ]]; then read -r identity < .safeshot-signing; fi
    [[ "$identity" =~ ^[a-fA-F0-9]{40}$ ]] || { echo "Missing Apple Development identity" >&2; exit 1; }
    security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}' |
      grep -Fix "$identity" >/dev/null || { echo "Invalid preview identity" >&2; exit 1; }
    ;;
  --adhoc) ;;
  *) echo "Usage: $0 --adhoc | --development" >&2; exit 2 ;;
esac
. script/compile.sh
compile_shot release
work=$(mktemp -d "$PWD/.build/preview.XXXXXXXX")
app="$work/Shot42.app"
assemble_shot "$app"
sign_sparkle "$app" "$identity" --timestamp=none
if [[ "$identity" == - ]]; then
  codesign --sign - --identifier studio.safeshot.mac --timestamp=none "$app"
  ./script/package_dmg.sh --adhoc-preview "$work"
else
  codesign --sign "$identity" --identifier studio.safeshot.mac --options runtime \
    --timestamp=none --entitlements Resources/Shot42.entitlements "$app"
  codesign --verify --strict --deep "$app"
  xcrun swift script/verify_signature.swift "$app"
  ./script/package_dmg.sh --from "$work"
fi
echo "Preview $1 (not notarized): $work"
