#!/bin/bash
# 构建 release 版并打包成 dist/iCleaner.app，然后签名。
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${ICLEANER_SIGN_IDENTITY:-iCleaner Local Signing}"
APP="dist/iCleaner.app"

swift build -c release --product iCleaner
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "dist/iCleaner.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/iCleaner" "$APP/Contents/MacOS/iCleaner"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
# 图标和空状态插图，名称和 Info.plist、界面代码里的一致；少一张就停
for file in AppIcon.icns empty-scan.png empty-history.png empty-growth.png; do
    cp "Resources/$file" "$APP/Contents/Resources/$file"
done

# 先存进变量再匹配：直接接 grep -q 会提前关管道，在 pipefail 下可能误判为没有证书
identities="$(security find-identity -p codesigning)"
if [[ "$identities" == *"\"$IDENTITY\""* ]]; then
    echo "签名：${IDENTITY}"
    codesign --force --sign "$IDENTITY" "$APP"
else
    echo "签名：没有找到证书“${IDENTITY}”，改用临时签名（ad-hoc）。"
    echo "      重新构建后，已授予的“完全磁盘访问权限”可能失效。建证书的步骤见 docs/signing.md"
    codesign --force --sign - "$APP"
fi

codesign --verify --deep --strict "$APP"
echo "签名依据（证书签名应含 certificate，临时签名为 cdhash）："
codesign -d -r- "$APP" 2>/dev/null
echo "已生成 $APP"
