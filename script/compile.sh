#!/bin/bash
# Build only the bundle contents shared by development and distribution.
assemble_shot() {
  local candidate=$1
  mkdir -p "$candidate/Contents/MacOS" "$candidate/Contents/Resources"
  install -m 755 "$bin/Shot42" "$candidate/Contents/MacOS/Shot42"
  cp Resources/Info.plist "$candidate/Contents/Info.plist"
  cp Resources/Shot42Template.svg "$candidate/Contents/Resources/"
  iconutil -c icns Resources/Shot42.iconset -o "$candidate/Contents/Resources/Shot42.icns"
}

# Sourced by the run and review scripts. The linked SDK controls the AppKit
# appearance even when the compiler resolves all new SwiftUI symbols.
compile_shot() {
  local configuration=$1
  local sdk
  local args=()
  if [[ -n "${SAFE_SHOT_NATIVE:-}" ]]; then
    args=(--build-system native --scratch-path .build/native-qa --sdk "$(xcrun --show-sdk-path)")
  fi
  xcrun swift build -c "$configuration" --product Shot42 ${args[@]+"${args[@]}"}
  bin=$(xcrun swift build -c "$configuration" --show-bin-path ${args[@]+"${args[@]}"})
  sdk=$(xcrun vtool -show-build "$bin/Shot42" | awk '$1=="sdk" {print int($2)}')
  if (( sdk < 26 )) && [[ -z "${SAFE_SHOT_NATIVE:-}" ]]; then
    echo "SwiftPM 生成的二进制标记为 SDK ${sdk}，改用本机 SDK 重新链接以启用新版 AppKit。"
    SAFE_SHOT_NATIVE=1 compile_shot "$configuration"
    return
  fi
  if (( sdk < 26 )); then echo "请安装 Xcode 26 或更新版本。" >&2; return 1; fi
  echo "已验证链接 SDK ${sdk}，最低运行系统为 macOS 14。"
}
