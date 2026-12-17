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
mode="${1:-run}"
case "$mode" in
  run|--verify|--build-only|--settings|--request-access|--debug|--logs) ;;
  *) echo "usage: $0 [--verify|--build-only|--settings|--request-access|--debug|--logs]"; exit 2 ;;
esac
if [[ -d "$app" ]]; then xcrun swift script/relaunch.swift "$app"; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/SafeShot" "$app/Contents/MacOS/SafeShot"
cp Resources/Info.plist "$app/Contents/Info.plist"
iconutil -c icns Resources/SafeShot.iconset -o "$app/Contents/Resources/SafeShot.icns"
codesign --force --sign "${SAFE_SHOT_SIGN_IDENTITY:--}" --identifier studio.safeshot.mac "$app"
codesign --verify --strict "$app"
echo "$app"
case "$mode" in
  --build-only) exit 0 ;;
  --debug) exec xcrun lldb -- "$app/Contents/MacOS/SafeShot" ;;
  --settings|--request-access) open -n "$app" --args "$mode" ;;
  *) open -n "$app" ;;
esac
if [[ "$mode" == --logs ]]; then
  exec /usr/bin/log stream --info --style compact --predicate 'process == "SafeShot"'
fi
sleep 1
ps -axo comm= | grep -Fx "$app/Contents/MacOS/SafeShot" >/dev/null || {
  echo "Safe Shot 启动验证未通过" >&2
  exit 1
}
echo "Safe Shot 已在菜单栏运行。"
