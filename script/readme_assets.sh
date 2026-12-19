#!/bin/bash
# Opt-in documentation build. Never called from the app, package or test scripts.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v cwebp >/dev/null || { echo "Install cwebp to encode the README images." >&2; exit 1; }
. script/compile.sh
SAFE_SHOT_NATIVE=1 compile_shot debug
work=$(mktemp -d "$PWD/.build/readme.XXXXXXXX")
echo "Rendering in $work"
# Use the same SwiftPM objects as the native tests, without launching Shot42.
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
  -I "$bin/Modules" -I "$bin/Pixels.build" \
  -F "$bin" -framework Sparkle -Xlinker -rpath -Xlinker "$bin" \
  -Xlinker -filelist -Xlinker "$bin/Shot42.product/Objects.LinkFileList" \
  script/readme_assets.swift -o "$work/gallery"
"$work/gallery" "$work"
for name in cover-en cover-zh studio; do
  cwebp -quiet -mt -sharp_yuv -q 95 -m 5 "$work/$name.png" -o "$work/$name.webp"
done
mkdir -p Docs/Readme
cp "$work"/{cover-en.webp,cover-zh.webp,studio.webp,textures.png} Docs/Readme/
echo "Inspect Docs/Readme before committing."
