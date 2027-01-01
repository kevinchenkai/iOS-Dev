import Darwin
import Foundation

public enum FileSystemError: Error, Equatable {
    case notFound(String)
    case permissionDenied(String)
    case isSymlink(String)
    case notDirectory(String)
    case crossesVolume(String)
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
/// 所以上级目录中途被替换也不会走到别处。只提供读取元数据的方法。
public final class DirectoryHandle: Sendable {
    let descriptor: Int32
    public let path: String
    public let node: FileNode

    private init(descriptor: Int32, path: String) throws {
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
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw FileSystemError.current(path) }
        return try DirectoryHandle(descriptor: fd, path: path)
    }

    /// 打开直属子目录。是链接、不是目录或在另一个卷上都会失败。
    public func openChild(_ name: String) throws -> DirectoryHandle {
        guard RelativePath.isValid(name) else { throw PathError.invalidComponent(name) }
        let childPath = path + "/" + name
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
        return child
    }

    /// 从当前目录逐级打开
    public func openDescendant(_ components: some Sequence<String>) throws -> DirectoryHandle {
        var current = self
        for name in components { current = try current.openChild(name) }
        return current
    }

    /// 读取直属子项的元数据，不跟随链接
    public func metadata(_ name: String) throws -> FileNode {
        guard RelativePath.isValid(name) else { throw PathError.invalidComponent(name) }
        var st = stat()
        guard fstatat(descriptor, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw FileSystemError.current(path + "/" + name)
        }
        return FileNode(st)
    }

    public func readLink(_ name: String) throws -> String {
        guard RelativePath.isValid(name) else { throw PathError.invalidComponent(name) }
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(descriptor, name, &buffer, buffer.count - 1)
        guard length >= 0 else { throw FileSystemError.current(path + "/" + name) }
        guard let target = String(validating: buffer.prefix(length), as: UTF8.self) else {
            throw FileSystemError.unreadableName(path + "/" + name)
        }
        return target
    }

    /// 直属子项名称，已排序，含隐藏项
    public func entryNames() throws -> [String] {
        // 另开一个描述符，读取位置互不影响
        let fd = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw FileSystemError.current(path) }
        guard let stream = fdopendir(fd) else {
            let error = FileSystemError.current(path)
            close(fd)
            throw error
        }
        defer { closedir(stream) }

        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw FileSystemError.current(path) }
                break
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(validating: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            guard let name else { throw FileSystemError.unreadableName(path) }
            if name != "." && name != ".." { names.append(name) }
        }
        return names.sorted()
    }

    /// 文件独占的字节数：不含与其他克隆共享的块，也就是删掉后真正能腾出的空间。
    /// 文件系统不支持时返回 nil。
    func privateBytes(_ name: String) -> Int64? {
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
