#!/bin/bash
# 打 DMG：PicBench.app + 「Applications」快捷方式（拖进去即安装）。需先运行 Scripts/make-app.sh。
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="PicBench"
[ -d "dist/$APP_NAME.app" ] || { echo "✘ 先运行 Scripts/make-app.sh 生成 dist/$APP_NAME.app"; exit 1; }

STAGING="$(mktemp -d)/dmg"
mkdir -p "$STAGING"
ditto "dist/$APP_NAME.app" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"

rm -f "dist/$APP_NAME.dmg"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -ov -format UDZO -imagekey zlib-level=9 \
    "dist/$APP_NAME.dmg" >/dev/null
rm -rf "$(dirname "$STAGING")"
echo "✔ 完成: $(pwd)/dist/$APP_NAME.dmg ($(stat -f%z "dist/$APP_NAME.dmg") bytes)"
