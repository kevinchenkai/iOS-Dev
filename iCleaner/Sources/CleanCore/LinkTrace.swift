import Darwin
import Foundation

/// 按系统查找路径的方式走一遍，记下经过的每一处，包括链接自己的位置。
/// 链接依赖的不只是终点，中间任何一处没了它都会断。
/// 只用来判断谁在被使用，不用来定位要处理的文件。
struct LinkTrace {
    enum End: Equatable {
        case program, other, broken
        /// 读不出来，或链接层数过多
        case unreadable
    }

    private(set) var places: [String] = []
    private(set) var end = End.other

    init(path: String) {
        var pending = Self.components(path)
        var current: [String] = []
        var linkCount = 0
        while let part = pending.popLast() {
            if part == ".." {
                _ = current.popLast()
                continue
            }
            current.append(part)
            let place = "/" + current.joined(separator: "/")
            places.append(place)

            var st = stat()
            guard lstat(place, &st) == 0 else {
                end = [ENOENT, ENOTDIR].contains(errno) ? .broken : .unreadable
                return
            }
            let node = FileNode(st)
            guard node.kind == .symlink else {
                let canRun = node.isProgramFile && faccessat(AT_FDCWD, place, X_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0
                end = canRun ? .program : .other
                continue
            }
            linkCount += 1
            guard linkCount <= 32, let target = Self.target(of: place) else {
                end = .unreadable
                return
            }
            if target.hasPrefix("/") { current = [] } else { current.removeLast() }
            pending += Self.components(target)
        }
        // 上面没有模仿系统的所有细节（例如 `文件/..` 其实走不通），系统自己也能走到才算数
        var traced = stat(), actual = stat()
        if end == .program {
            guard lstat("/" + current.joined(separator: "/"), &traced) == 0, stat(path, &actual) == 0,
                  traced.st_dev == actual.st_dev, traced.st_ino == actual.st_ino else {
                end = .broken
                return
            }
        }
    }

    /// 倒序，方便从末尾取下一段
    private static func components(_ path: String) -> [String] {
        path.split(separator: "/").filter { $0 != "." }.map(String.init).reversed()
    }

    private static func target(of link: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let length = readlink(link, &buffer, buffer.count)
        guard length > 0, length < buffer.count else { return nil }
        return String(validating: buffer.prefix(length), as: UTF8.self)
    }
}
