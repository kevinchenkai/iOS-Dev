#!/bin/bash
# 静态检查 + 单元测试。额外参数会传给 swift test，例如 --filter VolumeSpace。
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/check-readonly.sh

# 只有 Command Line Tools 时，要手动指定 Swift Testing 的位置
DEV="$(xcode-select -p)"
F="$DEV/Library/Developer/Frameworks"
L="$DEV/Library/Developer/usr/lib"
if [ -d "$F/Testing.framework" ]; then
    swift test -Xswiftc -F"$F" -Xlinker -F"$F" \
        -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
else
    swift test "$@"
fi
