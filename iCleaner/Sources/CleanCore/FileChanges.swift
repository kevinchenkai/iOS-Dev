import Darwin
import Foundation

// 全项目唯一会修改文件系统的文件，`test.sh` 会检查：
// - 别处不能出现修改文件的系统调用；
// - `moveEntry`、`unlinkFile`、`removeEmptyFolder` 只有 `CleanExecutor` 能用；
// - `makeFolder`、`newFile`、`replaceFile`、`lockFile`、`discardFile` 只有 `AppFolder` 能用，只碰 iCleaner 自己的数据目录。

/// 目录句柄下的一个条目。废纸篓不单独打开，从主目录句柄出发访问，路径里不允许有链接。
struct EntryPlace: Sendable {
    let directory: DirectoryHandle
    let name: String
    private let isInTrash: Bool

    init(_ directory: DirectoryHandle, _ name: String) {
        self.directory = directory
        self.name = name
        isInTrash = false
    }

    private init(trashOf home: HomeDirectory, _ name: String) {
        directory = home.handle
        self.name = name
        isInTrash = true
    }

    static func trash(of home: HomeDirectory, _ name: String) -> EntryPlace { EntryPlace(trashOf: home, name) }

    /// 从句柄出发的路径。只可能是一个名称，或者 `.Trash/` 加一个名称
    fileprivate func relativePath() throws -> String {
        _ = try directory.check(name)
        return isInTrash ? ".Trash/" + name : name
    }

    func metadata() throws -> FileNode {
        let relative = try relativePath()
        if isInTrash { _ = try EntryPlace.checkedTrash(directory) }
        var st = stat()
        guard fstatat(directory.descriptor, relative, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw FileSystemError.current(directory.path + "/" + relative) }
        return FileNode(st)
    }

    /// 打开这个位置上的目录，用来核对移过来的内容
    func openDirectory() throws -> DirectoryHandle {
        let relative = try relativePath(), path = directory.path + "/" + relative
        let fd = openat(directory.descriptor, relative, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw FileSystemError.current(path) }
        return try DirectoryHandle(descriptor: fd, path: path)
    }

    /// 废纸篓必须是当前用户自己的、同一个卷上的普通目录，而且能写、能打开：移过去之后要核对里面的内容
    static func checkTrash(of home: HomeDirectory) throws {
        let node = try checkedTrash(home.handle)
        guard node.ownerID == getuid(), faccessat(home.handle.descriptor, ".Trash", W_OK | X_OK, AT_EACCESS) == 0 else {
            throw FileSystemError.permissionDenied(home.path + "/.Trash")
        }
        // 没有“完全磁盘访问权限”时，系统在这一步拒绝。只打开，不列出里面有什么
        let fd = openat(home.handle.descriptor, ".Trash", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw FileSystemError.current(home.path + "/.Trash") }
        close(fd)
    }

    private static func checkedTrash(_ home: DirectoryHandle) throws -> FileNode {
        let node = try home.metadata(".Trash")
        guard node.kind == .directory else { throw FileSystemError.notDirectory(home.path + "/.Trash") }
        guard node.device == home.node.device else { throw FileSystemError.crossesVolume(home.path + "/.Trash") }
        return node
    }
}

// MARK: - 清理

/// 在同一个卷里改名。目标已经存在就失败，两边的路径都不跟随链接。
func moveEntry(from source: EntryPlace, to destination: EntryPlace) throws {
    let from = try source.relativePath(), to = try destination.relativePath()
    guard renameatx_np(
        source.directory.descriptor, from, destination.directory.descriptor, to,
        UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
    ) == 0 else { throw FileSystemError.current(source.directory.path + "/" + from) }
}

extension DirectoryHandle {
    /// 删除一个文件或链接本身。有程序正开着它时，系统会拒绝
    func unlinkFile(_ name: String) throws {
        let path = try check(name)
        guard unlinkat(descriptor, name, AT_NODELETEBUSY) == 0 else { throw FileSystemError.current(path) }
    }

    /// 移除空目录。里面还有东西时，系统会拒绝
    func removeEmptyFolder(_ name: String) throws {
        let path = try check(name)
        guard unlinkat(descriptor, name, AT_REMOVEDIR) == 0 else { throw FileSystemError.current(path) }
    }
}

// MARK: - iCleaner 自己的数据

/// 只能在末尾追加的文件，每次追加都落盘
final class AppendOnlyFile: Sendable {
    private let descriptor: Int32
    private let path: String

    fileprivate init(descriptor: Int32, path: String) {
        self.descriptor = descriptor
        self.path = path
    }

    deinit { close(descriptor) }

    func append(_ data: Data) throws {
        try writeAll(data, to: descriptor, path: path)
    }
}

/// 持有期间别人拿不到同一把锁；进程退出或崩溃时系统自动释放
final class ExclusiveLock: Sendable {
    private let descriptor: Int32
    fileprivate init(descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }
}

private func writeAll(_ data: Data, to descriptor: Int32, path: String) throws {
    try data.withUnsafeBytes { bytes in
        var written = 0
        while written < bytes.count {
            let count = Darwin.write(descriptor, bytes.baseAddress! + written, bytes.count - written)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw FileSystemError.current(path) }
            written += count
        }
    }
    guard fsync(descriptor) == 0 else { throw FileSystemError.current(path) }
}

extension DirectoryHandle {
    /// 打开子目录，没有就新建（只有自己能访问）
    func makeFolder(_ name: String) throws -> DirectoryHandle {
        let path = try check(name)
        guard mkdirat(descriptor, name, 0o700) == 0 || errno == EEXIST else { throw FileSystemError.current(path) }
        return try openChild(name)
    }

    /// 新建文件，已经存在就失败
    func newFile(_ name: String) throws -> AppendOnlyFile {
        let path = try check(name)
        let fd = openat(descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FileSystemError.current(path) }
        return AppendOnlyFile(descriptor: fd, path: path)
    }

    /// 整个替换：先写好临时文件，再一步换上去，中途出错时原来的内容不变
    func replaceFile(_ name: String, with data: Data) throws {
        let path = try check(name)
        let temporary = name + "." + UUID().uuidString + ".tmp"
        let file = try newFile(temporary)
        do {
            try file.append(data)
            guard renameat(descriptor, temporary, descriptor, name) == 0 else { throw FileSystemError.current(path) }
        } catch {
            unlinkat(descriptor, temporary, 0)
            throw error
        }
    }

    /// 锁在别人手里时，`waits` 为真就一直等，否则返回 nil
    func lockFile(_ name: String, waits: Bool) throws -> ExclusiveLock? {
        let path = try check(name), flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | (waits ? 0 : O_NONBLOCK)
        // 几个并发同时用 O_CREAT 新建同一个文件时，系统会偶发报“不存在”。
        // 所以先打开现成的，没有才独占新建；被别人抢先建好了就回头再打开。次数有限，目录真没了也会停
        for _ in 0..<100 {
            var fd = openat(descriptor, name, flags)
            if fd < 0, errno == ENOENT { fd = openat(descriptor, name, flags | O_CREAT | O_EXCL, 0o600) }
            if fd >= 0 {
                let lock = ExclusiveLock(descriptor: fd)
                var st = stat()
                // 两个锁名指向同一个文件时会自己等自己，这样的锁不能用
                guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else { throw FileSystemError.failed(path, code: EMLINK) }
                return lock
            }
            if errno == EWOULDBLOCK { return nil }
            guard [EINTR, EEXIST, ENOENT].contains(errno) else { break }
        }
        throw FileSystemError.current(path)
    }

    func discardFile(_ name: String) throws {
        let path = try check(name)
        guard unlinkat(descriptor, name, 0) == 0 else { throw FileSystemError.current(path) }
    }
}
