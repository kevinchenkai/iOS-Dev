#!/bin/bash
# 静态检查：M3 之前，Sources 里不允许出现任何会修改文件或启动外部命令的 API。
# 先用正反例自测规则本身，再检查源码。只是防止疏忽，不能代替评审。
set -euo pipefail
cd "$(dirname "$0")/.."

B='(^|[^[:alnum:]_])'
E='([^[:alnum:]_]|$)'
# 名字足够特别：出现就拦，包括赋值给变量、带模块名前缀的写法
ANYWHERE='removeItem|trashItem|moveItem|copyItem|linkItem|replaceItem|replaceItemAt|recycle|createDirectory|createFile|createSymbolicLink|setAttributes|setResourceValues'
ANYWHERE="$ANYWHERE|unlink|unlinkat|rmdir|truncate|Process|removefile|removefileat|renameat|renamex_np|renameatx_np|ftruncate|clonefile|clonefileat|fclonefileat|copyfile|fcopyfile|linkat|symlinkat"
ANYWHERE="$ANYWHERE|fchmod|fchmodat|lchmod|chown|fchown|lchown|fchownat|chflags|fchflags|lchflags|utimes|futimes|lutimes|utimensat|futimens|setattrlist|setattrlistat|fsetattrlist|setxattr|fsetxattr|removexattr|fremovexattr|acl_set_fd|acl_set_file"
ANYWHERE="$ANYWHERE|mkdirat|mkstemp|mkdtemp|mkfifo|mknod|fopen|freopen|fdopen|fwrite|pwrite|writev|exchangedata"
ANYWHERE="$ANYWHERE|posix_spawn|posix_spawnp|popen|execv|execve|execvp|fork|vfork|NSTask|NSAppleScript|NSUserScriptTask|NSUserUnixTask|dlopen|dlsym|syscall|OutputStream"
# 常见词：像函数调用、带模块名、或当作值传来传去时才拦。.system(size:)、.remove(x) 不算
CALLS='remove|rename|link|symlink|chmod|mkdir|creat|system|write|openx_np'
# 其中不会和本项目变量名重名的，才检查“当作值传来传去”
VALUES='remove|rename|chmod|mkdir|creat|openx_np'
PATTERN="$B($ANYWHERE)$E"
PATTERN="$PATTERN|(^|[^[:alnum:]_.])($CALLS)\(|(Darwin|Foundation)\.($CALLS)$E|[=(,:][[:space:]]*($VALUES)[[:space:]]*(\$|[,);])"
PATTERN="$PATTERN|O_(WRONLY|RDWR|CREAT|TRUNC|APPEND)|forWriting|forUpdating"
# 任何 .write( 都拦（写文件时参数常换行，只看一行分不清），只放行命令行工具的标准输出
WRITE='\.write\('
STANDARD='FileHandle\.standard(Output|Error)\.write\('

# 直接读文件系统的调用，只允许出现在这几个文件里：它们负责先检查能不能读再访问
SYSCALLS='l?stat|fstat|fstatat|open|openat|readlink|readlinkat|access|faccessat|realpath|opendir|fdopendir|scandir|getattrlist|getattrlistat|getattrlistbulk|getxattr|listxattr|statfs|fts_open|glob|mmap'
READ="(^|[^[:alnum:]_.])($SYSCALLS)\\(|Darwin\\.($SYSCALLS)$E"
READ="$READ|$B(FileManager|InputStream|FileWrapper|DispatchIO|contentsOfFile|contentsOfDirectory|forReadingFrom|forReadingAtPath|checkResourceIsReachable|resourceValues|contentsOf)$E"
# 两种例外：给数组追加内容；只查磁盘容量
HARMLESS='\.(append|insert)\(contentsOf:|resourceValues\(forKeys:\[\.volumeTotalCapacityKey,\.volumeAvailableCapacityKey\]\)'
READERS='/(DirectoryHandle|LinkTrace)\.swift:[0-9]+ \|'
# 直接按字符拆路径会漏掉组合符前面的斜杠，只能用 RelativePath.swift 里的函数。按 .utf8 比较的不算
CUT='split|hasPrefix|hasSuffix|contains|starts|firstIndex|lastIndex|range|ranges|firstRange|components|trimmingPrefix|trimPrefix|replacing|replacingOccurrences'
SPLIT="$B($CUT)\\(([^()\"]|\\([^()]*\\))*\"[^\"]*/|[=!]=\"/\"|\"/\"[[:space:]]*[=!]=|charactersIn:\"[^\"]*/"
SPLITTER='/RelativePath\.swift:[0-9]+ \|'

# 把源码整理成每条语句一行，输出“文件:行号 | 内容”：换行的参数接回来，符号两边的空白去掉，检查就不受排版影响。
# 有注释时再出一份去掉注释的，免得注释隔开参数；带注释的那份也留着，免得把字符串里的 // 当成注释而漏看。
statements() {
    find "$1" -name '*.swift' -type f -print0 | xargs -0 perl -e '
        sub show { my ($file, $line, $text) = @_; $text =~ s/\s*([()\[\],:.=])\s*/$1/g; print "$file:$line | $text\n" if $text ne "" }
        for my $file (@ARGV) {
            open(my $in, "<", $file) or exit 2;
            my $source = do { local $/; <$in> };
            my $bare = $source;
            $bare =~ s{(/\*.*?\*/)}{ "\n" x ($1 =~ tr/\n//) }gse;
            $bare =~ s{(^|\s)//[^\n]*}{$1}gm;
            for my $text ($bare eq $source ? ($source) : ($source, $bare)) {
                my ($number, $start, $joined) = (0, 0, "");
                for my $line (split /\n/, $text) {
                    $number++;
                    $line =~ s/^\s+|\s+$//g;
                    next if $line eq "";
                    if ($joined =~ /[(\[,:.=]$/ or $joined ne "" && $line =~ /^[)\],:.=]/) { $joined .= " $line"; next }
                    show($file, $start, $joined);
                    ($start, $joined) = ($number, $line);
                }
                show($file, $start, $joined);
            }
        }'
}

# 没有匹配不算出错
pick() { grep -E "$@" || [ $? -eq 1 ]; }

# 打印有问题的行。0 = 有问题，1 = 没有，其他 = 出错
violations() {
    local text found
    text="$(statements "$1")" || return 2
    [ -n "$text" ] || return 2
    found="$(
        # 先去掉允许的那一次调用再找，同一行里的其他调用照样拦。任何一步出错都算检查失败
        pick "$PATTERN" <<< "$text" &&
        sed -E "s/$STANDARD//g" <<< "$text" | pick "$WRITE" &&
        pick -v "$READERS" <<< "$text" | sed -E "s/$HARMLESS//g" | pick "$READ" &&
        pick -v "$SPLITTER" <<< "$text" | sed -E 's/"[^"]*"\.utf8//g' | pick "$SPLIT"
    )" || return 2
    [ -n "$found" ] || return 1
    sort -u <<< "$found"
}

sample="$(mktemp -d)"
trap 'rm -r "$sample"' EXIT
expect() { # 期望的退出码 文本
    local status=0
    printf '%s\n' "$2" > "$sample/Sample.swift"
    violations "$sample" > /dev/null || status=$?
    if [ "$status" -ne "$1" ]; then
        echo "静态检查的规则本身有问题（期望 $1，实际 $status）：$2" >&2
        exit 1
    fi
}
for text in 'try fm.removeItem(at: u)' 'unlink(p)' 'Darwin.unlink(p)' 'let f = Darwin.unlink' 'let f = unlink' 'system("x")' \
    'let p = Process()' 'Foundation.Process()' 'let p = Process.init()' 'let p: Process = .init()' '_ = Process.run(u, arguments: a)' 'try handle.truncate(atOffset: 0)' \
    'FileHandle.standardOutput.write(d); try d.write(to: u)' 'rename(a, b)' 'let r = Darwin.rename' 'let move = rename' 'run(rename, a)' \
    'open(p, O_RDWR)' 'fopen(path, "w")' 'Darwin.write(fd, p, n)' 'write(fd, p, n)' 'Darwin.chown(p, u, g)' \
    'FileHandle(forWritingTo: url)' 'try data.write(to: url)' $'try data.write(\n    to: url)' 'handle.write(data)' \
    'lstat(p, &st)' 'Darwin.open(p, O_RDONLY)' 'realpath(p, nil)' 'try Data(contentsOf: u)' $'try Data(\n    contentsOf: u)' \
    'Darwin.fstatat(fd, n, &st, 0)' 'Darwin.openat(fd, n, 0)' 'Darwin.readlinkat(fd, n, b, c)' 'let f = Darwin.lstat' \
    'try url.resourceValues(forKeys: [.fileSizeKey])' 'a.append(contentsOf: b); try Data(contentsOf: u)' \
    'path.split(separator: "/")' 'path.hasPrefix("/")' 'name.contains("/")' 'path.split(separator:"/")' $'path.hasPrefix(\n    "/"\n)' \
    $'path.split(\n    separator: "/", omittingEmptySubsequences: false\n)' $'path.split( // 说明\n    separator /* 说明 */ : "/")' \
    'path.split { $0 == "/" }' 'path.components(separatedBy: "/")' 'path.hasPrefix(home.path + "/")' 'path.hasPrefix("bundles/")' \
    'x.utf8.starts(with: "~/".utf8) || x.hasPrefix("~/")' $'Darwin\n    .lstat(p, &st)' 'lstat (p, &st)' 'let u = "https://x"; unlink(p)' \
    'FileManager.default.fileExists(atPath: p)' \
    'NSWorkspace.shared.recycle([u])' 'try fm.trashItem(at: u, resultingItemURL: nil)'; do
    expect 0 "$text"
done
for text in '.font(.system(size: 4))' 'case unlinkedBundle' 'RunningProcess(id: 1)' 'set.remove(x)' 'case isSymlink(String)' 'case directory, symlink, other' 'files[1] = link' \
    'list.append(contentsOf: x)' 'try url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])' 'pathComponents(path)' $'list.append(\n    contentsOf: x)' 'path.utf8.starts(with: "~/".utf8)' 'name.utf8.contains(UInt8(ascii: "/"))' 'parts.joined(separator: "/")' \
    'DirectoryHandle.open(absolutePath: p)' 'openWindow(id: x)' 'struct ProcessSnapshot' 'FileHandle.standardError.write(data)' 'var link = links.files[1]' 'link.seen += 1'; do
    expect 1 "$text"
done

status=0
violations Sources || status=$?
case $status in
    1) echo "静态检查通过：没有修改文件的 API，底层读取只在指定文件里" ;;
    0) echo "静态检查失败：上面的代码用了禁止的 API（见 AGENTS.md）" >&2; exit 1 ;;
    *) echo "静态检查失败：读取源码出错" >&2; exit 1 ;;
esac
