#!/bin/bash
# 静态检查 + 单元测试。额外参数会传给 swift test，例如 --filter VolumeSpace。
set -euo pipefail
cd "$(dirname "$0")/.."

# 1. 静态检查：M3 之前，源码里不允许出现任何会修改文件或启动外部命令的 API
WORDS='removeItem|trashItem|moveItem|copyItem|linkItem|replaceItem|replaceItemAt|recycle|createDirectory|createFile|createSymbolicLink|setAttributes'
WORDS="$WORDS|unlink|unlinkat|rmdir|remove|removefile|rename|renameat|renamex_np|renameatx_np|truncate|ftruncate|clonefile|copyfile|link|linkat|symlink|symlinkat"
WORDS="$WORDS|chmod|fchmod|chflags|fchflags|utimes|setattrlist|setxattr|removexattr|mkdir|mkdirat|creat"
WORDS="$WORDS|Process|posix_spawn|posix_spawnp|system|popen|execv|execve|fork|NSAppleScript|NSUserScriptTask"
# 整词且后面跟着括号；前面是点的 .system(size:) 是字体，.remove( 是集合操作，不算
FORBIDDEN="(^|[^[:alnum:]_.])($WORDS)\\(|\\.(removeItem|trashItem|moveItem|copyItem|linkItem|replaceItem|replaceItemAt|recycle|createDirectory|createFile|createSymbolicLink|setAttributes)\\(|Darwin\\.($WORDS)\\(|O_(WRONLY|RDWR|CREAT|TRUNC)|\\.write\\(to"
if grep -rnE "$FORBIDDEN" Sources; then
    echo "静态检查失败：上面的代码用了禁止的 API（见 AGENTS.md）" >&2
    exit 1
fi
echo "静态检查通过：源码里没有删除类 API"

# 2. 单元测试。只有 Command Line Tools 时，要手动指定 Swift Testing 的位置
DEV="$(xcode-select -p)"
F="$DEV/Library/Developer/Frameworks"
L="$DEV/Library/Developer/usr/lib"
if [ -d "$F/Testing.framework" ]; then
    swift test -Xswiftc -F"$F" -Xlinker -F"$F" \
        -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
else
    swift test "$@"
fi
