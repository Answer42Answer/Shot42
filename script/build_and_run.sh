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
installed="$app"
if [[ ! -e "$app" && -d "$PWD/dist/Safe Shot.app" ]]; then
  installed="$PWD/dist/Safe Shot.app"
  codesign --verify --strict -R '=identifier "studio.safeshot.mac"' "$installed"
fi
old_requirement=""
if [[ -d "$installed" ]]; then
  old_requirement=$(codesign -d -r- "$installed" 2>&1 | sed -n 's/^designated => //p')
fi
old_cn=$(printf '%s\n' "$old_requirement" | sed -n 's/.*certificate leaf\[subject\.CN\] = "\([^"]*\)".*/\1/p')
valid_identities=$(security find-identity -v -p codesigning 2>/dev/null || true)
has_valid_identity() {
  local sha=$1
  printf '%s\n' "$valid_identities" | awk '/^[[:space:]]*[0-9]+\)/ {print toupper($2)}' | grep -Fxq "$(printf '%s' "$sha" | tr '[:lower:]' '[:upper:]')"
}
resolve_identity_by_cn() {
  local cn=$1
  printf '%s\n' "$valid_identities" | awk -v target="$cn" '
    /^[[:space:]]*[0-9]+\)/ {
      sha = toupper($2)
      line = $0
      sub(/^[^"]*"/, "", line)
      sub(/"[^"]*$/, "", line)
      if (line == target && !seen[sha]++) print sha
    }
  '
}
resolve_preferred_identity() {
  local prefix
  for prefix in "Developer ID Application: " "Apple Development: "; do
    local matches
    matches=$(printf '%s\n' "$valid_identities" | awk -v pfx="$prefix" '
      /^[[:space:]]*[0-9]+\)/ {
        sha = toupper($2)
        line = $0
        sub(/^[^"]*"/, "", line)
        sub(/"[^"]*$/, "", line)
        if (index(line, pfx) == 1 && !seen[sha]++) print sha
      }
    ')
    if [[ -n "$matches" ]]; then
      printf '%s\n' "$matches"
      return 0
    fi
  done
}
save_signing_identity() {
  local sha=$1
  local old_umask
  old_umask=$(umask)
  umask 077
  printf '%s\n' "$sha" > .safeshot-signing
  umask "$old_umask"
  chmod 600 .safeshot-signing
}

identity="${SAFE_SHOT_SIGN_IDENTITY:-}"
if [[ -n "$identity" ]]; then
  if [[ ! "$identity" =~ ^[A-Fa-f0-9]{40}$ ]]; then
    echo "SAFE_SHOT_SIGN_IDENTITY 无效，已保留原应用。" >&2
    exit 1
  fi
elif [[ -f .safeshot-signing ]]; then
  IFS= read -r identity < .safeshot-signing
  if [[ ! "$identity" =~ ^[A-Fa-f0-9]{40}$ ]]; then
    echo "本机签名配置无效，已保留原应用。" >&2
    exit 1
  fi
  if ! has_valid_identity "$identity"; then
    if [[ -n "$old_cn" ]]; then
      matches=$(resolve_identity_by_cn "$old_cn")
      match_count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
      if (( match_count == 1 )); then
        identity=$(printf '%s\n' "$matches" | sed '/^$/d')
        save_signing_identity "$identity"
        echo "检测到旧签名证书已轮换，已切换为同名称有效证书（${old_cn} / ${identity}）并更新 .safeshot-signing，以保留系统权限。"
      else
        echo "已安装应用的签名证书「${old_cn}」在钥匙串中不存在或存在多张同名证书，拒绝降级为临时签名以免丢失系统权限。" >&2
        exit 1
      fi
    else
      echo "本机签名配置中的证书已不在钥匙串中，已保留原应用。" >&2
      exit 1
    fi
  fi
elif [[ -n "$old_cn" ]]; then
  matches=$(resolve_identity_by_cn "$old_cn")
  match_count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
  if (( match_count == 1 )); then
    identity=$(printf '%s\n' "$matches" | sed '/^$/d')
    save_signing_identity "$identity"
    echo "已匹配已安装应用的签名证书（${old_cn} / ${identity}）并写入 .safeshot-signing，以保留系统权限。"
  else
    echo "已安装应用的签名证书「${old_cn}」在钥匙串中不存在或存在多张同名证书，拒绝降级为临时签名以免丢失系统权限。" >&2
    exit 1
  fi
elif [[ ! -d "$installed" ]]; then
  preferred=$(resolve_preferred_identity || true)
  preferred_count=$(printf '%s\n' "$preferred" | sed '/^$/d' | wc -l | tr -d ' ')
  if (( preferred_count == 1 )); then
    identity=$(printf '%s\n' "$preferred" | sed '/^$/d')
    save_signing_identity "$identity"
    echo "已选择稳定的本机签名证书（${identity}）并写入 .safeshot-signing，后续更新可继承系统权限。"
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
if [[ -d "$installed" ]]; then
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
