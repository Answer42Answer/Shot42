#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then echo "Shot42 需要 macOS 14 或更新版本。" >&2; exit 1; fi
xcrun --find swift >/dev/null
./script/check.sh
xcrun swift test
. script/compile.sh
compile_shot release
app="$PWD/dist/Shot42.app"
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
candidate="$work/Shot42.app"
assemble_shot "$candidate"
sign_sparkle "$candidate" "${identity:--}" --timestamp=none
codesign --force --sign "${identity:--}" --identifier studio.safeshot.mac "$candidate"
codesign --verify --strict --deep "$candidate"
# First installation after the rename: retire the signed predecessor only after
# we have a valid replacement. Leave other apps and user-installed copies alone.
installed="$app"
if [[ ! -e "$app" && -d "$PWD/dist/Safe Shot.app" ]]; then
  installed="$PWD/dist/Safe Shot.app"
  codesign --verify --strict -R '=identifier "studio.safeshot.mac"' "$installed"
fi
if [[ -d "$installed" ]]; then
  old_requirement=$(codesign -d -r- "$installed" 2>&1 | sed -n 's/^designated => //p')
  if [[ -n "$old_requirement" ]] && ! codesign --verify -R "=$old_requirement" "$candidate"; then
    echo "新包与已安装版本的签名身份不一致，未替换应用。请使用相同的签名证书。" >&2
    exit 1
  fi
  xcrun swift script/relaunch.swift "$installed"
  mv "$installed" "$work/previous.bundle"
fi
if ! mv "$candidate" "$app"; then
  if [[ -d "$work/previous.bundle" ]]; then mv "$work/previous.bundle" "$installed"; fi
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
  --debug) cleanup_previous; exec xcrun lldb -- "$app/Contents/MacOS/Shot42" ;;
  --settings|--request-access) open -n "$app" --args "$mode" ;;
  *) open -n "$app" ;;
esac
sleep 1
ps -axo comm= | grep -Fx "$app/Contents/MacOS/Shot42" >/dev/null || {
  echo "Shot42 启动验证未通过" >&2
  exit 1
}
cleanup_previous
echo "Shot42 已启动。"
if [[ "$mode" == --logs ]]; then
  exec /usr/bin/log stream --info --style compact --predicate 'process == "Shot42"'
fi
