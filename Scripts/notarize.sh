#!/bin/bash
# Developer ID 签名 + 公证 + staple（需要 Apple Developer 账号）
# 用法：
#   DEVELOPER_ID_APPLICATION="Developer ID Application: Your Name (TEAMID)" \
#   APPLE_ID="you@example.com" TEAM_ID="TEAMID" APP_PASSWORD="xxxx-xxxx-xxxx-xxxx" \
#   Scripts/notarize.sh
#
# APP_PASSWORD 是 appleid.apple.com 生成的 App 专用密码，不是登录密码。
# 未配置证书时不要运行本脚本。
set -euo pipefail
cd "$(dirname "$0")/.."

APP="dist/PicBench.app"
ZIP="dist/PicBench-notarize.zip"

: "${DEVELOPER_ID_APPLICATION:?请设置 DEVELOPER_ID_APPLICATION}"
: "${APPLE_ID:?请设置 APPLE_ID}"
: "${TEAM_ID:?请设置 TEAM_ID}"
: "${APP_PASSWORD:?请设置 APP_PASSWORD}"

[ -d "$APP" ] || { echo "缺少 $APP，请先运行 Scripts/make-app.sh"; exit 1; }

echo "==> Developer ID 签名（hardened runtime）"
codesign --force --deep --options runtime --timestamp \
  --sign "$DEVELOPER_ID_APPLICATION" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> 打包用于公证"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "==> 提交公证（等待结果）"
xcrun notarytool submit "$ZIP" \
  --apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$APP_PASSWORD" --wait

echo "==> Staple"
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=4 "$APP"

echo "✔ 公证完成：$APP"
