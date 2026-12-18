#!/bin/bash
# Package the verified bundle without replacing, launching or re-signing the local app.
set -euo pipefail
cd "$(dirname "$0")/.."
folder="$PWD/dist"
if (( $# != 0 )); then
  if [[ $# != 2 || $1 != --from || ! -d "$2" ]]; then
    echo "Usage: $0 [--from staging-directory]" >&2
    exit 2
  fi
  folder=$(cd "$2" && pwd)
fi
app="$folder/Safe Shot.app"
info="$app/Contents/Info.plist"
if [[ ! -f "$info" ]]; then
  echo '请先运行 ./script/build_and_run.sh --verify 生成发行构建。' >&2
  exit 1
fi
cmp Resources/Info.plist "$info"
version=$(plutil -extract CFBundleShortVersionString raw "$info")
build=$(plutil -extract CFBundleVersion raw "$info")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]]
arch=$(lipo -archs "$app/Contents/MacOS/SafeShot")
case "$arch" in
  arm64|x86_64) ;;
  "arm64 x86_64"|"x86_64 arm64") arch=universal ;;
  *) echo "不支持的架构 $arch" >&2; exit 1 ;;
esac

name="Safe-Shot-$version-macOS-$arch.dmg"
out="$folder/$name"
if [[ -e "$out" || -L "$out" ]]; then
  echo "已存在 $out，未覆盖。" >&2
  exit 1
fi
codesign --verify --strict --deep -R '=anchor apple generic and identifier "studio.safeshot.mac"' "$app"
mkdir -p .build
tmp=$(mktemp -d "$PWD/.build/dmg.XXXXXXXX")
mount="$tmp/volume"
mkdir "$tmp/root" "$mount" "$tmp/install"
attached=false
cleanup() {
  if [[ "$attached" == true ]]; then
    hdiutil detach "$mount" -quiet || return
  fi
  if [[ "$tmp" == "$PWD"/.build/dmg.* ]]; then
    rm -rf "$tmp"
  fi
}
trap cleanup EXIT
ditto "$app" "$tmp/root/Safe Shot.app"
ln -s /Applications "$tmp/root/Applications"
hdiutil create -quiet -volname "Safe Shot $version" -fs HFS+ -format UDZO \
  -srcfolder "$tmp/root" "$tmp/$name"
hdiutil verify -quiet "$tmp/$name"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$tmp/$name"
attached=true
[[ -L "$mount/Applications" && "$(readlink "$mount/Applications")" == /Applications ]]
codesign --verify --strict --deep "$mount/Safe Shot.app"

# Check the exact copy a drag install would create, without touching /Applications.
copy="$tmp/install/Safe Shot.app"
ditto "$mount/Safe Shot.app" "$copy"
hdiutil detach "$mount" -quiet
attached=false
codesign --verify --strict --deep "$copy"
diff -qr "$app/Contents" "$copy/Contents"
echo "已验证 Safe Shot $version ($build) $arch 的磁盘映像、应用程序快捷方式、签名与复制结果。"
mv "$tmp/$name" "$out"
if [[ "$folder" == "$PWD/dist" ]]; then
  (cd dist && shasum -a 256 "$name")
  echo '此脚本只打包并校验内容，不提交 Apple 公证。'
fi
