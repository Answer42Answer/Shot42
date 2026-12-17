#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then echo "Safe Shot 需要 macOS 14 或更新版本。" >&2; exit 1; fi
xcrun --find swift >/dev/null
./script/check.sh
xcrun swift test
xcrun swift build -c release --product SafeShot
bin=$(xcrun swift build -c release --show-bin-path)
app="$PWD/dist/Safe Shot.app"
# Only stop this exact copy. Do not interrupt other installations.
while read -r pid binary; do
  if [[ "$binary" == "$app/Contents/MacOS/SafeShot" ]]; then
    echo "请先从菜单栏退出此版本 Safe Shot，以免丢失未保存的编辑。"
    exit 1
  fi
done < <(ps -axo pid=,comm=)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/SafeShot" "$app/Contents/MacOS/SafeShot"
cp Resources/Info.plist "$app/Contents/Info.plist"
iconutil -c icns Resources/SafeShot.iconset -o "$app/Contents/Resources/SafeShot.icns"
codesign --force --sign "${SAFE_SHOT_SIGN_IDENTITY:--}" --identifier studio.safeshot.mac "$app"
codesign --verify --strict "$app"
if [[ ${1:-} == --build-only ]]; then echo "$app"; exit 0; fi
open "$app"
