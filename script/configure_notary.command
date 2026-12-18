#!/bin/bash
set -euo pipefail
echo 'Safe Shot · Apple 公证设置'
echo '凭据由 Apple 的 notarytool 验证后存入本机钥匙串。可用 Control-C 取消。'
echo '使用 Apple 账户时，若询问 API 密钥文件路径，请直接按回车。'
echo '请到 https://account.apple.com 的「登录和安全 → App 专用密码」生成专用密码。'
echo '只在 notarytool 的密码提示下输入专用密码，不要使用 Apple 账户登录密码。'
teams=$(security find-identity -v -p codesigning |
  sed -nE '/"Developer ID Application:/s/.*\(([A-Z0-9]{10})\)".*/\1/p' | sort -u)
if [[ -n "$teams" ]]; then
  printf '本机 Developer ID 对应的 Team ID\n%s\n' "$teams"
else
  echo '尚未检测到 Developer ID Application 签名身份，Team ID 可在开发者账户的会员信息页查看。'
fi
exec xcrun notarytool store-credentials SafeShot-Notary --validate
