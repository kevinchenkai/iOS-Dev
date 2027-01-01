#!/bin/bash
# 静态检查：Sources 里会修改文件的 API 只允许出现在 FileChanges.swift，启动外部命令的哪里都不行。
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
COMMANDS='Process|posix_spawn|posix_spawnp|popen|execv|execve|execvp|fork|vfork|NSTask|NSAppleScript|NSUserScriptTask|NSUserUnixTask|dlopen|dlsym|syscall'
RUN="$B($COMMANDS)$E|(^|[^[:alnum:]_.])system\\(|(Darwin|Foundation)\\.system$E"
PATTERN="$B($ANYWHERE)$E"
PATTERN="$PATTERN|(^|[^[:alnum:]_.])($CALLS)\(|(Darwin|Foundation)\.($CALLS)$E|[=(,:][[:space:]]*($VALUES)[[:space:]]*(\$|[,);])"
PATTERN="$PATTERN|O_(WRONLY|RDWR|CREAT|TRUNC|APPEND)|forWriting|forUpdating"
# 任何 .write( 都拦（写文件时参数常换行，只看一行分不清），只放行命令行工具的标准输出
WRITE='\.write\('
CHANGER='/FileChanges\.swift:[0-9]+ \|'
STANDARD='FileHandle\.standard(Output|Error)\.write\('

# 直接读文件系统的调用，只允许出现在这几个文件里：它们负责先检查能不能读再访问
SYSCALLS='l?stat|fstat|fstatat|open|openat|readlink|readlinkat|access|faccessat|realpath|opendir|fdopendir|scandir|getattrlist|getattrlistat|getattrlistbulk|getxattr|listxattr|statfs|fts_open|glob|mmap'
READ="(^|[^[:alnum:]_.])($SYSCALLS)\\(|Darwin\\.($SYSCALLS)$E"
READ="$READ|$B(FileManager|InputStream|FileWrapper|DispatchIO|contentsOfFile|contentsOfDirectory|forReadingFrom|forReadingAtPath|checkResourceIsReachable|resourceValues|contentsOf)$E"
# 两种例外：给数组追加内容；只查磁盘容量
HARMLESS='\.(append|insert)\(contentsOf:|resourceValues\(forKeys:\[\.volumeTotalCapacityKey,\.volumeAvailableCapacityKey\]\)'
READERS='/(DirectoryHandle|LinkTrace|FileChanges)\.swift:[0-9]+ \|'
# 直接按字符拆路径会漏掉组合符前面的斜杠，只能用 RelativePath.swift 里的函数。按 .utf8 比较的不算
CUT='split|hasPrefix|hasSuffix|contains|starts|firstIndex|lastIndex|range|ranges|firstRange|components|trimmingPrefix|trimPrefix|replacing|replacingOccurrences'
SPLIT="$B($CUT)\\(([^()\"]|\\([^()]*\\))*\"[^\"]*/|[=!]=\"/\"|\"/\"[[:space:]]*[=!]=|charactersIn:\"[^\"]*/"
SPLITTER='/RelativePath\.swift:[0-9]+ \|'
# FileChanges.swift 里的方法也各有固定的使用者：清理只有执行入口能用，写自己的数据只有 AppFolder 能用
CLEAN="$B(moveEntry|unlinkFile|removeEmptyFolder)$E"
CLEANER='/(FileChanges|CleanExecutor)\.swift:[0-9]+ \|'
STORE="$B(makeFolder|newFile|replaceFile|lockFile|discardFile)$E"
STORER='/(FileChanges|AppFolder)\.swift:[0-9]+ \|'
# 真正动手的开关只在界面的确认流程里打开，放回原处只从 HistoryModel 发起；命令行只能扫描和演练。
# 不管写成 .real、Mode.real 还是带全名都算；`.restore` 前面有东西才是调用，单独的是日志类型
REAL='\.real'"$E"
STARTER='/(CleanExecutor|CleanModel)\.swift:[0-9]+ \|'
RESTORE='[])}[:alnum:]_?!]\.restore'"$E"
RESTORER='/(CleanExecutor|HistoryModel)\.swift:[0-9]+ \|'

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
        pick "$RUN" <<< "$text" &&
        pick -v "$CHANGER" <<< "$text" | pick "$PATTERN" &&
        pick -v "$CHANGER" <<< "$text" | sed -E "s/$STANDARD//g" | pick "$WRITE" &&
        pick -v "$CLEANER" <<< "$text" | pick "$CLEAN" &&
        pick -v "$STORER" <<< "$text" | pick "$STORE" &&
        pick -v "$STARTER" <<< "$text" | pick "$REAL" &&
        pick -v "$RESTORER" <<< "$text" | pick "$RESTORE" &&
        pick -v "$READERS" <<< "$text" | sed -E "s/$HARMLESS//g" | pick "$READ" &&
        pick -v "$SPLITTER" <<< "$text" | sed -E 's/"[^"]*"\.utf8//g' | pick "$SPLIT"
    )" || return 2
    [ -n "$found" ] || return 1
    sort -u <<< "$found"
}

sample="$(mktemp -d)"
trap 'rm -r "$sample"' EXIT
# 每个样例放进单独的目录，全部写好后一次检查，再逐个核对有没有被拦
count=0
expect() { # 0 = 应当拦下，1 = 应当放行；文本；[文件名]
    count=$((count + 1))
    mkdir "$sample/$count"
    printf '%s\n' "$2" > "$sample/$count/${3:-Sample}.swift"
    expected[count]=$1
    texts[count]=$2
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
    'try moveEntry(from: a, to: b)' 'directory.unlinkFile(n)' 'folder.replaceFile(n, with: d)' 'run(items, mode: .real)' 'let m: Mode = .real' \
    'run(items, mode: CleanExecutor.Mode.real)' 'let m = Mode.real' 'run(items, mode: ok ? .real : .rehearsal)' $'run(items, mode: CleanExecutor\n    .Mode.real)' \
    'try await executor.restore(entry)' $'try await CleanExecutor(environment: e)\n    .restore(entry)' 'let f = executor.restore' \
    'NSWorkspace.shared.recycle([u])' 'try fm.trashItem(at: u, resultingItemURL: nil)'; do
    expect 0 "$text"
done
for text in '.font(.system(size: 4))' 'case unlinkedBundle' 'RunningProcess(id: 1)' 'set.remove(x)' 'case isSymlink(String)' 'case directory, symlink, other' 'files[1] = link' \
    'list.append(contentsOf: x)' 'try url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])' 'pathComponents(path)' $'list.append(\n    contentsOf: x)' 'path.utf8.starts(with: "~/".utf8)' 'name.utf8.contains(UInt8(ascii: "/"))' 'parts.joined(separator: "/")' \
    'DirectoryHandle.open(absolutePath: p)' 'openWindow(id: x)' 'struct ProcessSnapshot' 'FileHandle.standardError.write(data)' 'var link = links.files[1]' 'link.seen += 1' \
    'batch.kind == .restore ? a : b' 'for batch in batches where batch.kind == .restore {' 'case .restored: done()' 'let x = y.realPath'; do
    expect 1 "$text"
done

# 各自的文件里放行，换个文件、或者启动外部命令就不行
expect 1 'unlinkat(fd, n, 0); renameatx_np(a, b, c, d, e); Darwin.write(fd, p, n)' FileChanges
expect 0 'let p = Process()' FileChanges
expect 0 'system("x")' FileChanges
expect 0 'unlinkat(fd, n, 0)' CleanExecutor
expect 1 'try moveEntry(from: a, to: b); try d.unlinkFile(n); run(items, mode: .real)' CleanExecutor
expect 0 'try d.unlinkFile(n)' AppFolder
expect 1 'try folder.replaceFile(n, with: d)' AppFolder
expect 0 'try folder.replaceFile(n, with: d)' CleanExecutor
expect 1 'run(items, mode: .real)' CleanModel
expect 0 'run(items, mode: .real)' HistoryModel
expect 1 'try await executor.restore(entry)' HistoryModel
expect 0 'try await executor.restore(entry)' HistoryView
expect 0 'try await executor.restore(entry)' CleanModel
expect 0 'try await executor.restore(entry)' CommandLineTool

found="$(violations "$sample")" || { echo "静态检查的规则本身有问题：样例没能检查" >&2; exit 1; }
for number in $(seq "$count"); do
    actual=1
    if [[ "$found" == *"$sample/$number/"* ]]; then actual=0; fi
    if [ "$actual" -ne "${expected[number]}" ]; then
        echo "静态检查的规则本身有问题（期望 ${expected[number]}，实际 $actual）：${texts[number]}" >&2
        exit 1
    fi
done

status=0
violations Sources || status=$?
case $status in
    1) echo "静态检查通过：修改文件和底层读取都只在指定的文件里" ;;
    0) echo "静态检查失败：上面的代码用了禁止的 API（见 AGENTS.md）" >&2; exit 1 ;;
    *) echo "静态检查失败：读取源码出错" >&2; exit 1 ;;
esac
