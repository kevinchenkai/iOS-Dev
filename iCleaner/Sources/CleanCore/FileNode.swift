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

/// 磁盘上的同一个对象。名称看着一样的可能是两个文件，判断“是不是同一个”只能用它。
public struct FileID: Hashable, Sendable {
    public let device: Int32
    public let inode: UInt64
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
        flags = st.st_flags
        modified = Timestamp(st.st_mtimespec)
        changed = Timestamp(st.st_ctimespec)
    }

    public var id: FileID { FileID(device: device, inode: inode) }

    /// 内容还在云端、本地只有占位的文件或目录
    public var isCloudPlaceholder: Bool { flags & UInt32(SF_DATALESS) != 0 }

    /// 被锁定或受系统保护，正常情况下不能删除
    public var isLocked: Bool {
        flags & UInt32(UF_IMMUTABLE | UF_APPEND | UF_DATAVAULT | SF_IMMUTABLE | SF_APPEND | SF_RESTRICTED | SF_NOUNLINK) != 0
    }

    /// 可能是程序：普通文件、不为空、内容在本机。能不能执行要另外问系统，只看权限位不知道对谁有效。
    var isProgramFile: Bool { kind == .file && size > 0 && !isCloudPlaceholder }

    /// 还是原来那个对象，内容也没变。改名和删掉另一个硬链接都会更新状态变更时间，所以不比较它；
    /// `removedLinks` 是已经删掉的硬链接个数。
    func isSameObject(as other: FileNode, removedLinks: Int = 0) -> Bool {
        id == other.id && kind == other.kind && size == other.size && ownerID == other.ownerID && flags == other.flags
            && modified == other.modified && linkCount == other.linkCount - removedLinks
    }

    /// 修改时间可以随意改（解压时常恢复成旧时间），状态变更时间不行，取较晚的一个
    public var latestChange: Timestamp { max(modified, changed) }
}
