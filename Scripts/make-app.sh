#!/bin/bash
# 组装 PicBench.app：release 编译 → bundle → 剥离本地符号 → ad-hoc 签名 → LaunchServices 注册
# 用法：Scripts/make-app.sh                  # 默认通用二进制（arm64 + x86_64）
#       PB_ARCHS=native Scripts/make-app.sh  # 只编本机架构（本地开发更快）
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="PicBench"
MODE="${PB_ARCHS:-universal}"

echo "==> Release 编译（${MODE}）"
# macOS 27.2 的 Command Line Tools 缺少 SwiftUIMacros 插件（SwiftUI 的 @State 等宏无法展开）；
# 检测到插件缺失时回退到仍以 struct 形式提供 State 的 macOS 26.5 SDK（只影响这类环境，CI 有完整 Xcode 不会触发）。
SWIFT_ARGS=(-c release --product "$APP_NAME")
if [ "$MODE" = "universal" ]; then
    SWIFT_ARGS+=(--arch arm64 --arch x86_64)
fi
PLUGIN_DIR="$(dirname "$(xcrun --find swift-frontend)")/../lib/swift/host/plugins"
FALLBACK_SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
if [ ! -e "$PLUGIN_DIR/libSwiftUIMacros.dylib" ] && [ -d "$FALLBACK_SDK" ]; then
    echo "    （当前工具链缺少 SwiftUIMacros 插件，回退 SDK: ${FALLBACK_SDK}）"
    SWIFT_ARGS+=(--sdk "$FALLBACK_SDK")
fi
swift build "${SWIFT_ARGS[@]}"

# 产物路径：新版 SwiftBuild 布局把单架构与通用产物都放在 .build/out/Products/Release（.build/release 是它的符号链接）；
# 旧版布局的通用产物在 .build/apple/Products/Release 或 .build/apple/Release。按候选逐个校验架构。
# 注意 lipo -verify_arch 一次只能校验一个架构，这里用 lipo -archs 判断。
is_universal() { local a; a=$(lipo -archs "$1" 2>/dev/null); [[ "$a" == *arm64* && "$a" == *x86_64* ]]; }
CANDIDATES=(".build/release/$APP_NAME" ".build/out/Products/Release/$APP_NAME"
            ".build/apple/Products/Release/$APP_NAME" ".build/apple/Release/$APP_NAME")
BIN=""
for candidate in "${CANDIDATES[@]}"; do
    [ -f "$candidate" ] || continue
    if [ "$MODE" = "universal" ] && ! is_universal "$candidate"; then
        continue
    fi
    BIN="$candidate"
    break
done
if [ -z "$BIN" ]; then
    echo "✘ 找不到 $APP_NAME 的 ${MODE} 产物"; exit 1
fi
echo "==> 产物: $BIN ($(lipo -archs "$BIN"))"

APP="dist/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp Scripts/assets/Info.plist "$APP/Contents/Info.plist"
# 可执行文件名必须与 Info.plist 的 CFBundleExecutable 一致，否则 bundle 无法启动
EXE_IN_PLIST=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP/Contents/Info.plist")
if [ "$EXE_IN_PLIST" != "$APP_NAME" ]; then
    echo "✘ CFBundleExecutable=${EXE_IN_PLIST} 与产物名 ${APP_NAME} 不一致"; exit 1
fi

# 剥离本地符号（须在签名之前）：发布版二进制里约 60% 是符号名。
# UUID 不变，崩溃符号化仍可用 .build/apple/Products/Release/PicBench.dSYM（不随包分发，发版时另行归档）。
strip -x "$APP/Contents/MacOS/$APP_NAME"
echo "==> 已剥离本地符号: $(stat -f%z "$APP/Contents/MacOS/$APP_NAME") bytes"

# 声明中英文本地化（系统菜单/标准控件随 AppleLanguages 切换）
for lang in zh_CN en; do
    mkdir -p "$APP/Contents/Resources/$lang.lproj"
    touch "$APP/Contents/Resources/$lang.lproj/Localizable.strings"
done

if [ -f Scripts/assets/AppIcon.icns ]; then
    cp Scripts/assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
    echo "==> 图标已嵌入"
else
    echo "==> （无图标文件，跳过）"
fi

# 签名：优先用自签证书（身份稳定：屏幕录制等权限在更新版本后仍然有效），不可用时回退 ad-hoc。
# 无 Developer ID 时 Gatekeeper 仍会要求「仍要打开」；对外分发做签名 + 公证见 Scripts/notarize.sh。
#   本机：默认使用 ~/Library/Keychains/PicBenchSigning.keychain-db（密码存于登录钥匙串的通用密码项）
#   CI：PB_SIGNING_KEYCHAIN / PB_SIGNING_KEYCHAIN_PASSWORD / PB_SIGNING_IDENTITY 由 workflow 注入
SIGN_KEYCHAIN="${PB_SIGNING_KEYCHAIN:-}"
SIGN_IDENTITY="${PB_SIGNING_IDENTITY:-}"
SIGN_PASSWORD="${PB_SIGNING_KEYCHAIN_PASSWORD:-}"
DEFAULT_KEYCHAIN="$HOME/Library/Keychains/PicBenchSigning.keychain-db"
if [ -z "$SIGN_IDENTITY" ] && [ -z "${CI:-}" ] && [ -f "$DEFAULT_KEYCHAIN" ]; then
    SIGN_KEYCHAIN="$DEFAULT_KEYCHAIN"
    SIGN_IDENTITY="PicBench Self-Signed Signing"
    SIGN_PASSWORD="$(security find-generic-password -s picbench-signing-keychain -w 2>/dev/null || true)"
fi
SIGNED="ad-hoc"
if [ -n "$SIGN_IDENTITY" ] && [ -f "$SIGN_KEYCHAIN" ] && [ -n "$SIGN_PASSWORD" ]; then
    if [ -n "${PB_SIGNING_KEYCHAIN:-}" ]; then
        # 外部指定的钥匙串（CI）：登记进搜索列表，codesign 找私钥要靠它
        security list-keychains -d user -s "$SIGN_KEYCHAIN" $(security list-keychains -d user | tr -d '"') 2>/dev/null || true
    fi
    security unlock-keychain -p "$SIGN_PASSWORD" "$SIGN_KEYCHAIN"
    if security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null | grep -q "\"$SIGN_IDENTITY\""; then
        if codesign --force --keychain "$SIGN_KEYCHAIN" --sign "$SIGN_IDENTITY" "$APP"; then
            SIGNED="$SIGN_IDENTITY"
        else
            echo "⚠ 自签证书签名失败，诊断信息："
            security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>&1 | sed 's/^/    /'
            security show-keychain-info "$SIGN_KEYCHAIN" 2>&1 | sed 's/^/    /'
            if [ -n "${CI:-}" ]; then
                echo "✘ CI 上签名失败：没有稳定身份的包会让用户的系统权限在更新后失效，中止发布"; exit 1
            fi
        fi
    fi
fi
if [ "$SIGNED" = "ad-hoc" ]; then
    codesign --force --sign - "$APP"
fi
echo "==> 签名: $SIGNED"
codesign --verify --deep --strict "$APP"

# 注册 LaunchServices：双击图片可用『打开方式』选择本应用（CI 上跳过）
if [ -z "${CI:-}" ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
fi

echo "✔ 完成: $(pwd)/$APP"
