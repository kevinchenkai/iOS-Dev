import Darwin
import Foundation

public enum FileSystemError: Error, Equatable {
    case notFound(String)
    case permissionDenied(String)
    case isSymlink(String)
    case notDirectory(String)
    case crossesVolume(String)
    /// 在禁区里，没有访问
    case offLimits(String)
    /// 读取元数据之后、打开之前被换成了别的对象，或遍历期间有变动
    case changed(String)
    case unreadableName(String)
    case failed(String, code: Int32)

    static func current(_ path: String) -> FileSystemError {
        let code = errno
        switch code {
        case ENOENT: return .notFound(path)
        case EACCES, EPERM: return .permissionDenied(path)
        case ELOOP: return .isSymlink(path)
        case ENOTDIR: return .notDirectory(path)
        default: return .failed(path, code: code)
        }
    }
}

/// 已打开的目录。所有子项都从这个句柄出发按名称访问，不再用完整路径重新查找，
/// 所以上级目录中途被替换也不会走到别处。这个文件里只有读取的方法，会修改文件的在 `FileChanges.swift`。
public final class DirectoryHandle: Sendable {
    let descriptor: Int32
    public let path: String
    public let node: FileNode

    /// 接管已经打开的目录描述符
    init(descriptor: Int32, path: String) throws {
        var st = stat()
        guard fstat(descriptor, &st) == 0 else {
            let error = FileSystemError.current(path)
            close(descriptor)
            throw error
        }
        self.descriptor = descriptor
        self.path = path
        node = FileNode(st)
    }

    deinit { close(descriptor) }

    /// 打开绝对路径。路径中任何一级是链接都会失败，调用方要先传入真实路径。
    public static func open(absolutePath path: String) throws -> DirectoryHandle {
        guard !pathComponents(path).contains(where: PathPolicy.isForbiddenName) else { throw FileSystemError.offLimits(path) }
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw FileSystemError.current(path) }
        return try DirectoryHandle(descriptor: fd, path: path)
    }

    /// 按名称访问子项之前都要先过这一关，返回子项的完整路径。`.git` 在任何位置都不碰，连元数据也不读。
    func check(_ name: String) throws -> String {
        guard RelativePath.isValid(name) else { throw PathError.invalidComponent(name) }
        let childPath = path + "/" + name
        guard !PathPolicy.isForbiddenName(name) else { throw FileSystemError.offLimits(childPath) }
        return childPath
    }

    /// 打开直属子目录。是链接、不是目录或在另一个卷上都会失败。
    /// - Parameter expected: 之前读到的元数据；打开的若不是同一个对象则失败
    public func openChild(_ name: String, expecting expected: FileNode? = nil) throws -> DirectoryHandle {
        let childPath = try check(name)
        let fd = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            let error = FileSystemError.current(childPath)
            // 对链接使用 O_DIRECTORY 时系统返回 ENOTDIR，这里区分开，方便说明原因
            if case .notDirectory = error, let child = try? metadata(name), child.kind == .symlink {
                throw FileSystemError.isSymlink(childPath)
            }
            throw error
        }
        let child = try DirectoryHandle(descriptor: fd, path: childPath)
        guard child.node.device == node.device else { throw FileSystemError.crossesVolume(childPath) }
        if let expected, child.node != expected { throw FileSystemError.changed(childPath) }
        return child
    }

    /// 从当前目录逐级打开
    public func openDescendant(_ components: some Sequence<String>) throws -> DirectoryHandle {
        var current = self
        for name in components { current = try current.openChild(name) }
        return current
    }

    /// 确认从打开到现在，目录里的条目没有增减
    func verifyUnchanged() throws {
        var st = stat()
        guard fstat(descriptor, &st) == 0 else { throw FileSystemError.current(path) }
        guard FileNode(st) == node else { throw FileSystemError.changed(path) }
    }

    /// 读取直属子项的元数据，不跟随链接
    public func metadata(_ name: String) throws -> FileNode {
        let childPath = try check(name)
        var st = stat()
        guard fstatat(descriptor, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw FileSystemError.current(childPath) }
        return FileNode(st)
    }

    public func readLink(_ name: String) throws -> String {
        let childPath = try check(name)
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(descriptor, name, &buffer, buffer.count - 1)
        guard length >= 0 else { throw FileSystemError.current(childPath) }
        guard let target = String(validating: buffer.prefix(length), as: UTF8.self) else { throw FileSystemError.unreadableName(childPath) }
        return target
    }

    /// 直属子项名称，已排序，含隐藏项
    public func entryNames() throws -> [String] {
        try entries().map(\.name)
    }

    /// 直属子项的名称和类型，已排序。类型是列目录时顺带得到的，只适合决定往哪走；
    /// 文件系统没给时为 nil，要自己查元数据。安全判断一律用 `metadata`。
    func entries() throws -> [(name: String, kind: FileNode.Kind?)] {
        // 另开一个描述符，读取位置互不影响
        let fd = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw FileSystemError.current(path) }
        guard let stream = fdopendir(fd) else {
            let error = FileSystemError.current(path)
            close(fd)
            throw error
        }
        defer { closedir(stream) }

        let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
        var found: [(name: String, kind: FileNode.Kind?)] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw FileSystemError.current(path) }
                break
            }
            // 系统返回的是变长记录，只能按实际长度读，不能把整个 d_name 复制出来
            let length = Int(entry.pointee.d_namlen)
            guard nameOffset + length <= Int(entry.pointee.d_reclen) else { throw FileSystemError.unreadableName(path) }
            let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(entry) + nameOffset, count: length)
            guard let name = String(validating: bytes, as: UTF8.self) else { throw FileSystemError.unreadableName(path) }
            if name == "." || name == ".." { continue }
            let kind: FileNode.Kind? = switch Int32(entry.pointee.d_type) {
            case DT_DIR: .directory
            case DT_REG: .file
            case DT_LNK: .symlink
            case DT_UNKNOWN: nil
            default: .other
            }
            found.append((name, kind))
            if found.count.isMultiple(of: 1024) { try Task.checkCancellation() }
        }
        return found.sorted { $0.name < $1.name }
    }

    /// 当前用户能启动的程序的身份；不能启动时为 nil
    func program(_ name: String) throws -> FileID? {
        let node = try metadata(name)
        return node.isProgramFile && faccessat(descriptor, name, X_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0 ? node.id : nil
    }

    /// 能不能增减里面的条目。移动一个目录时，它自己也要能写
    var isWritable: Bool { faccessat(descriptor, ".", W_OK | X_OK, AT_EACCESS) == 0 }

    /// 读取一个小文件的全部内容，不跟随链接；不是普通文件、不属于当前用户或超过上限都算失败。
    /// 只用来读 iCleaner 自己的配置、日志和项目的 Gradle 配置。
    func readFile(_ name: String, limit: Int = 64 * 1024) throws -> Data {
        let filePath = try check(name)
        let fd = openat(descriptor, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw FileSystemError.current(filePath) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw FileSystemError.current(filePath) }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid() else { throw FileSystemError.failed(filePath, code: EFTYPE) }
        guard let data = try? file.read(upToCount: limit + 1) ?? Data() else { throw FileSystemError.failed(filePath, code: EIO) }
        guard data.count <= limit else { throw FileSystemError.failed(filePath, code: EFBIG) }
        // 长度对不上，或读的时候文件变了，内容就不可信
        var after = stat()
        guard fstat(fd, &after) == 0, FileNode(after) == FileNode(st), data.count == Int(st.st_size) else { throw FileSystemError.changed(filePath) }
        return data
    }

    /// 文件独占的字节数：不含与其他克隆共享的块，也就是删掉后真正能腾出的空间。
    /// 文件系统不支持时返回 nil。
    func privateBytes(_ name: String) -> Int64? {
        guard (try? check(name)) != nil else { return nil }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        // 返回格式：4 字节总长度 + 8 字节大小，紧挨着，没有对齐
        var buffer = [UInt8](repeating: 0, count: 16)
        let status = getattrlistat(
            descriptor, name, &request, &buffer, buffer.count,
            UInt(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)
        )
        guard status == 0 else { return nil }
        return buffer.withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self) >= 12 ? $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) : nil
        }
    }
}

/// 用户主目录。创建时解析一次真实路径，之后都从这个句柄出发。
public struct HomeDirectory: Sendable {
    public let handle: DirectoryHandle

    public init(path: String = NSHomeDirectory()) throws {
        guard let resolved = realpath(path, nil) else { throw FileSystemError.current(path) }
        defer { free(resolved) }
        handle = try DirectoryHandle.open(absolutePath: String(cString: resolved))
    }

    public var path: String { handle.path }
}

public enum CloudFiles {
    /// 关闭本进程的“按需下载云端文件”。之后即使误读占位文件也只会报错，不会触发下载。
    public static func disableAutomaticDownload() -> Bool {
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
            IOPOL_SCOPE_PROCESS,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF
        ) == 0
    }
}
