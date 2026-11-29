#!/bin/bash
# 同步版本号到 Info.plist（版本号 / build 号）
# 用法：Scripts/set-version.sh 0.13.0 13
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?用法: Scripts/set-version.sh <version> <build>}"
BUILD="${2:?缺少 build 号}"
PLIST="Scripts/assets/Info.plist"

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD}" "$PLIST"
echo "✔ Info.plist → ${VERSION} (${BUILD})"
