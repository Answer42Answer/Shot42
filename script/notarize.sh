#!/bin/bash
# Deliberately independent of the running development bundle and its permissions.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "$*" >&2; exit 1; }
mode=${1:---check}
case "$mode" in
  --check|--rehearse|--release) ;;
  *) echo "Usage: $0 [--check|--rehearse|--release]" >&2; exit 2 ;;
esac
(( $# <= 1 )) || exit 2
profile=${SAFE_SHOT_NOTARY_PROFILE:-SafeShot-Notary}
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
build=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]] || fail '请检查版本号和构建号。'
for tool in notarytool stapler syspolicy_check; do xcrun --find "$tool" >/dev/null; done

if [[ "$mode" == --rehearse ]]; then
  signer=${SAFE_SHOT_SIGN_IDENTITY:-}
  if [[ -z "$signer" && -f .safeshot-signing ]]; then read -r signer < .safeshot-signing; fi
  [[ "$signer" =~ ^[0-9a-fA-F]{40}$ ]] || fail '演练需指定本机开发签名。'
  security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2}' |
    grep -Fix "$signer" >/dev/null || fail '演练仅使用 Apple Development 签名。'
  timestamp=--timestamp=none
else
  ids=$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2}')
  [[ -n "$ids" ]] || fail '缺少有效的 Developer ID Application 证书或对应的私钥。请在 Xcode 的 Manage Certificates 中检查。'
  signer=${SAFE_SHOT_DEVELOPER_ID:-$ids}
  [[ "$signer" =~ ^[0-9a-fA-F]{40}$ ]] || fail '存在多张证书，请用 SAFE_SHOT_DEVELOPER_ID 指定一张开发者 ID 应用签名身份的 SHA-1 指纹。'
  echo "$ids" | grep -Fix "$signer" >/dev/null || fail '未找到指定的 Developer ID Application 签名身份。'
  xcrun notarytool history -p "$profile" --output-format json >/dev/null ||
    fail '公证认证检查未通过，请检查网络和钥匙串配置。'
  echo '已找到 Developer ID Application 签名身份，Apple 公证认证通过。'
  [[ "$mode" != --check ]] || exit 0
  timestamp=--timestamp
fi

mkdir -p .build dist
if [[ "$mode" == --rehearse ]]; then
  work=$(mktemp -d "$PWD/.build/rehearse.XXXXXXXX")
else
  [[ -z "$(git status --porcelain)" ]] || fail '请先提交本次发行变更，确保安装包对应可追溯的提交。'
  if git rev-parse -q --verify "refs/tags/v$version" >/dev/null; then fail "v$version 已有标签，请更新版本。"; fi
  work="$PWD/.build/notary-$version-$build-$(git rev-parse HEAD)-$signer"
  mkdir -p "$work"
fi
app="$work/Shot42.app"
if [[ ! -f "$work/app-signed" ]]; then
  ./script/check.sh
  xcrun swift test
  . script/compile.sh
  SAFE_SHOT_NATIVE=1 compile_shot release
  assemble_shot "$app"
  sign_sparkle "$app" "$signer" "$timestamp"
  codesign --force --sign "$signer" --identifier studio.safeshot.mac --options runtime \
    "$timestamp" --entitlements Resources/Shot42.entitlements "$app"
  touch "$work/app-signed"
fi
codesign --verify --strict --deep -R '=anchor apple generic and identifier "studio.safeshot.mac"' "$app"
xcrun swift script/verify_signature.swift "$app"
echo "已验证 Shot42 $version ($build) 强化运行时与音频输入授权。"
if [[ "$mode" == --rehearse ]]; then
  ./script/package_dmg.sh --from "$work"
  echo "仅供演练，未调用 Apple 公证服务，不可发布。$work"
  exit 0
fi

# Once submitted, keep the ID across network failures and wait for the same job.
notarize() {
  local label=$1 archive=$2 id status
  local state="$work/$label"
  if [[ ! -s "$state.submit.json" ]]; then
    xcrun notarytool submit "$archive" -p "$profile" --no-wait --output-format json > "$state.tmp"
    plutil -extract id raw "$state.tmp" >/dev/null
    mv "$state.tmp" "$state.submit.json"
  fi
  id=$(plutil -extract id raw "$state.submit.json")
  echo "等待 Apple 审核 ${label}，提交编号 ${id}"
  if ! xcrun notarytool wait "$id" -p "$profile" --timeout 30m --output-format json > "$state.result.json"; then
    xcrun notarytool info "$id" -p "$profile" --output-format json > "$state.result.json"
  fi
  status=$(plutil -extract status raw "$state.result.json")
  case "$status" in
    Accepted) echo "$label 公证通过。" ;;
    "In Progress") fail 'Apple 仍在处理。再次运行 --release 将接续等待。' ;;
    *)
      xcrun notarytool log "$id" -p "$profile" "$state.log.json" || true
      fail "Apple 审核结果为 ${status}。请检查 ${state}.log.json" ;;
  esac
}
codesign --verify --strict -R '=certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
codesign -dvv "$app" 2>&1 | grep '^Timestamp=' >/dev/null || fail '缺少 Apple 可信时间戳。'
arch=$(lipo -archs "$app/Contents/MacOS/Shot42")
if [[ "$arch" == *" "* ]]; then arch=universal; fi
name="Shot42-$version-macOS-$arch.dmg"
dmg="$work/$name"
[[ ! -e "dist/$name" && ! -L "dist/$name" ]] || fail "dist/$name 已存在，未覆盖。"
if [[ ! -f "$work/app.submit.json" ]]; then
  ditto -c -k --keepParent "$app" "$work/Shot42.zip"
fi
notarize app "$work/Shot42.zip"
if ! xcrun stapler validate "$app" >/dev/null 2>&1; then xcrun stapler staple "$app"; fi
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"
if [[ ! -f "$dmg" ]]; then ./script/package_dmg.sh --from "$work"; fi
if [[ ! -f "$work/dmg.submit.json" ]]; then
  codesign --force --timestamp --sign "$signer" --identifier studio.safeshot.mac.dmg "$dmg"
fi
notarize dmg "$dmg"
if ! xcrun stapler validate "$dmg" >/dev/null 2>&1; then xcrun stapler staple "$dmg"; fi
./script/verify_distribution.sh "$dmg"
cp -n "$dmg" "dist/$name"
cmp "$dmg" "dist/$name"
echo "已生成 dist/${name}，尚未发布至 GitHub。"
