#!/bin/bash
# Upload a verified Shot42 DMG and its EdDSA-signed appcast.xml to the Aliyun OSS
# fallback mirror (oss://answer42/shot42/), then re-download and verify SHA-256.
# Uses local ossutil credentials (~/.ossutilconfig); never stores keys in git.
set -euo pipefail

[[ $# == 2 && -f "$1" && -s "$2" ]] || {
  echo "Usage: $0 path/to/Shot42-VERSION-macOS-arm64.dmg path/to/oss/appcast.xml" >&2
  exit 2
}

dmg="$1"
appcast="$2"
archive="$(basename "$dmg")"
[[ "$archive" =~ ^Shot42-[0-9]+\.[0-9]+\.[0-9]+-macOS-arm64\.dmg$ ]] || {
  echo "Unexpected DMG filename: $archive" >&2
  exit 2
}

command -v ossutil >/dev/null 2>&1 || {
  echo "ossutil is not installed." >&2
  exit 1
}

region="cn-shanghai"
endpoint="oss-cn-shanghai.aliyuncs.com"
bucket="oss://answer42/shot42"
public_base="https://answer42.oss-cn-shanghai.aliyuncs.com/shot42"

ossutil cp -f "$dmg" "$bucket/$archive" --region "$region" -e "$endpoint" --acl public-read
ossutil cp -f "$appcast" "$bucket/appcast.xml" --region "$region" -e "$endpoint" --acl public-read

tmp=$(mktemp -d /tmp/shot42-oss-verify.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL "$public_base/$archive" -o "$tmp/$archive"
curl -fsSL "$public_base/appcast.xml?t=$(date +%s)" -o "$tmp/appcast.xml"

expected_dmg=$(shasum -a 256 "$dmg" | awk '{print $1}')
actual_dmg=$(shasum -a 256 "$tmp/$archive" | awk '{print $1}')
[[ "$expected_dmg" == "$actual_dmg" ]] || {
  echo "OSS DMG SHA-256 mismatch: expected=$expected_dmg actual=$actual_dmg" >&2
  exit 1
}

cmp -s "$appcast" "$tmp/appcast.xml" || {
  echo "OSS appcast.xml content mismatch after upload" >&2
  exit 1
}

echo "Verified OSS mirror:"
echo "  DMG:     $public_base/$archive (sha256=$actual_dmg)"
echo "  Appcast: $public_base/appcast.xml"
