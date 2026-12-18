#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then echo "Safe Shot 需要 macOS 14 或更新版本。" >&2; exit 1; fi
xcrun --find swift >/dev/null
./script/check.sh
xcrun swift test
. script/compile.sh
compile_shot release
app="$PWD/dist/Safe Shot.app"
mode="${1:-run}"
case "$mode" in
  run|--verify|--build-only|--settings|--request-access|--debug|--logs) ;;
  *) echo "usage: $0 [--verify|--build-only|--settings|--request-access|--debug|--logs]"; exit 2 ;;
esac
# Prepare and sign a separate bundle first. A missing identity must not
# stop the installed app or silently downgrade it to ad hoc signing.
identity="${SAFE_SHOT_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f .safeshot-signing ]]; then
  IFS= read -r identity < .safeshot-signing
  if [[ ! "$identity" =~ ^[A-Fa-f0-9]{40}$ ]]; then
    echo "本机签名配置无效，已保留原应用。" >&2
    exit 1
  fi
fi
mkdir -p "$PWD/dist" "$PWD/.build"
work=$(mktemp -d "$PWD/.build/package.XXXXXX")
candidate="$work/Safe Shot.app"
assemble_shot "$candidate"
codesign --force --sign "${identity:--}" --identifier studio.safeshot.mac "$candidate"
codesign --verify --strict "$candidate"
if [[ -d "$app" ]]; then
  old_requirement=$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')
  if [[ -n "$old_requirement" ]] && ! codesign --verify -R "=$old_requirement" "$candidate"; then
    echo "新包与已安装版本的签名身份不一致，未替换应用。请使用相同的签名证书。" >&2
    exit 1
  fi
  xcrun swift script/relaunch.swift "$app"
  mv "$app" "$work/previous.bundle"
fi
if ! mv "$candidate" "$app"; then
  if [[ -d "$work/previous.bundle" ]]; then mv "$work/previous.bundle" "$app"; fi
  exit 1
fi
codesign --verify --strict "$app"
echo "$app"
# Keep rollback available until the new bundle has passed validation. Never
# leave an installable copy of every past build in Launch Services' search path.
cleanup_previous() {
  if [[ -d "$work/previous.bundle" ]]; then
    rm -rf "$work/previous.bundle"
  fi
  rmdir "$work"
}
case "$mode" in
  --build-only) cleanup_previous; exit 0 ;;
  --debug) cleanup_previous; exec xcrun lldb -- "$app/Contents/MacOS/SafeShot" ;;
  --settings|--request-access) open -n "$app" --args "$mode" ;;
  *) open -n "$app" ;;
esac
sleep 1
ps -axo comm= | grep -Fx "$app/Contents/MacOS/SafeShot" >/dev/null || {
  echo "Safe Shot 启动验证未通过" >&2
  exit 1
}
cleanup_previous
echo "Safe Shot 已启动。"
if [[ "$mode" == --logs ]]; then
  exec /usr/bin/log stream --info --style compact --predicate 'process == "SafeShot"'
fi
