#!/bin/bash
# 构建并安装到 /Applications/iCleaner.app。只会覆盖自己（按 bundle ID 确认）。
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID="com.local.icleaner"
DEST="/Applications/iCleaner.app"

./scripts/build.sh

if [ -e "$DEST" ] || [ -L "$DEST" ]; then
    existing="$(plutil -extract CFBundleIdentifier raw "$DEST/Contents/Info.plist" 2>/dev/null || true)"
    if [ -L "$DEST" ] || [ "$existing" != "$BUNDLE_ID" ]; then
        echo "中止：$DEST 已存在，但不是本项目安装的 App。" >&2
        exit 1
    fi
    if pkill -f "^$DEST/Contents/MacOS/iCleaner"; then
        echo "已退出正在运行的旧版本"
        sleep 1
    fi
    rm -rf "/Applications/iCleaner.app"
fi

ditto "dist/iCleaner.app" "$DEST"
codesign --verify --deep --strict "$DEST"
echo "已安装到 $DEST"
