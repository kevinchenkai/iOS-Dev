import Darwin
import Foundation

public struct Timestamp: Hashable, Sendable, Comparable {
    public let seconds: Int
    public let nanoseconds: Int

    init(_ spec: timespec) {
        seconds = spec.tv_sec
        nanoseconds = spec.tv_nsec
    }

    public static func < (a: Timestamp, b: Timestamp) -> Bool {
        (a.seconds, a.nanoseconds) < (b.seconds, b.nanoseconds)
    }

    public var date: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1e9) }
}

/// 一个文件或目录的元数据（不跟随链接）。同时用作执行前比对的身份依据。
public struct FileNode: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case file, directory, symlink, other
    }

    public let device: Int32
    public let inode: UInt64
    public let kind: Kind
    public let size: Int64
    public let allocatedBytes: Int64
    public let linkCount: Int
    public let ownerID: UInt32
    public let permissions: UInt16
    public let flags: UInt32
    public let modified: Timestamp
    public let changed: Timestamp

    init(_ st: stat) {
        device = st.st_dev
        inode = st.st_ino
        kind = switch st.st_mode & S_IFMT {
        case S_IFREG: .file
        case S_IFDIR: .directory
        case S_IFLNK: .symlink
        default: .other
        }
        size = st.st_size
        allocatedBytes = Int64(st.st_blocks) * 512
        linkCount = Int(st.st_nlink)
        ownerID = st.st_uid
        permissions = UInt16(st.st_mode & 0o7777)
        flags = st.st_flags
        modified = Timestamp(st.st_mtimespec)
        changed = Timestamp(st.st_ctimespec)
    }

    /// 内容还在云端、本地只有占位的文件或目录
    public var isCloudPlaceholder: Bool { flags & UInt32(SF_DATALESS) != 0 }

    /// 被锁定或受系统保护，正常情况下不能删除
    public var isLocked: Bool {
        flags & UInt32(UF_IMMUTABLE | UF_APPEND | UF_DATAVAULT | SF_IMMUTABLE | SF_APPEND | SF_RESTRICTED | SF_NOUNLINK) != 0
    }

    /// 像一个能启动的程序：普通文件、不为空、有执行权限、内容在本机
    var isRunnable: Bool { kind == .file && size > 0 && permissions & 0o111 != 0 && !isCloudPlaceholder }

    /// 修改时间可以随意改（解压时常恢复成旧时间），状态变更时间不行，取较晚的一个
    public var latestChange: Timestamp { max(modified, changed) }
}
