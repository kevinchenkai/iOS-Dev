#!/bin/bash
# 静态检查：M3 之前，Sources 里不允许出现任何会修改文件或启动外部命令的 API。
# 先用正反例自测规则本身，再检查源码。只是防止疏忽，不能代替评审。
set -euo pipefail
cd "$(dirname "$0")/.."

B='(^|[^[:alnum:]_])'
E='([^[:alnum:]_]|$)'
# 名字足够特别：出现就拦，包括赋值给变量、带模块名前缀的写法
ANYWHERE='removeItem|trashItem|moveItem|copyItem|linkItem|replaceItem|replaceItemAt|recycle|createDirectory|createFile|createSymbolicLink|setAttributes|setResourceValues'
ANYWHERE="$ANYWHERE|unlink|unlinkat|rmdir|removefile|removefileat|renameat|renamex_np|renameatx_np|ftruncate|clonefile|clonefileat|fclonefileat|copyfile|fcopyfile|linkat|symlinkat"
ANYWHERE="$ANYWHERE|fchmod|fchmodat|chflags|fchflags|lchflags|utimes|futimes|utimensat|setattrlist|setattrlistat|fsetattrlist|setxattr|fsetxattr|removexattr|mkdirat|mkstemp|mkfifo|mknod|fopen|freopen|fdopen|pwrite|exchangedata"
ANYWHERE="$ANYWHERE|posix_spawn|posix_spawnp|popen|execv|execve|execvp|fork|vfork|NSTask|NSAppleScript|NSUserScriptTask|NSUserUnixTask|dlopen|dlsym|syscall|OutputStream"
# 常见词：只在像函数调用时拦。前面是点的 .system(size:)、.remove(x) 不算
CALLS='remove|rename|truncate|link|symlink|chmod|mkdir|creat|system|Process|openx_np'
PATTERN="$B($ANYWHERE)$E|(^|[^[:alnum:]_.])($CALLS)\(|(Darwin|Foundation)\.($CALLS)$E|O_(WRONLY|RDWR|CREAT|TRUNC|APPEND)|forWriting|forUpdating|\.write\(to"

expect() { # 期望（hit/miss） 文本
    local status=0
    printf '%s\n' "$2" | grep -qE "$PATTERN" || status=$?
    if { [ "$1" = hit ] && [ $status -ne 0 ]; } || { [ "$1" = miss ] && [ $status -ne 1 ]; }; then
        echo "静态检查的规则本身有问题，期望 $1：$2" >&2
        exit 1
    fi
}
for text in 'try fm.removeItem(at: u)' 'unlink(p)' 'Darwin.unlink(p)' 'let f = Darwin.unlink' 'let f = unlink' 'system("x")' \
    'let p = Process()' 'Foundation.Process()' 'rename(a, b)' 'let r = Darwin.rename' 'open(p, O_RDWR)' 'fopen(path, "w")' \
    'FileHandle(forWritingTo: url)' 'try data.write(to: url)' 'NSWorkspace.shared.recycle([u])' 'try fm.trashItem(at: u, resultingItemURL: nil)'; do
    expect hit "$text"
done
for text in '.font(.system(size: 4))' 'case unlinkedBundle' 'RunningProcess(id: 1)' 'set.remove(x)' 'case isSymlink(String)' 'struct ProcessSnapshot' 'FileHandle.standardError.write(data)'; do
    expect miss "$text"
done

status=0
grep -rnE "$PATTERN" Sources || status=$?
case $status in
    1) echo "静态检查通过：源码里没有修改文件的 API" ;;
    0) echo "静态检查失败：上面的代码用了禁止的 API（见 AGENTS.md）" >&2; exit 1 ;;
    *) echo "静态检查失败：读取源码出错" >&2; exit 1 ;;
esac
