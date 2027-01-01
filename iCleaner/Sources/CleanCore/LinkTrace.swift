import Darwin
import Foundation

/// 按系统查找路径的方式走一遍，记下经过的每一处，包括链接自己的位置。
/// 链接依赖的不只是终点，中间任何一处没了它都会断。
/// 只用来判断谁在被使用，不用来定位要处理的文件。
struct LinkTrace {
    enum End: Equatable {
        case program(FileID)
        /// 走到了，但不是当前用户能启动的程序
        case other
        case broken
        /// 说不清通向哪里：读不出来、层数过多，或者要经过不能访问的位置
        case unknown
    }

    struct Place {
        /// 不存在时为 nil
        let id: FileID?
        /// 相对主目录的各级名称；在主目录之外为 nil
        let inHome: [String]?
    }

    private(set) var places: [Place] = []
    private(set) var end = End.other

    init(path: String, home: HomeDirectory) {
        var pending = Self.components(path)
        var current: [(name: String, id: FileID?)] = []
        var linkCount = 0
        while let part = pending.popLast() {
            if part == ".." {
                _ = current.popLast()
                continue
            }
            // 按身份认出主目录，换一种写法（例如 `/System/Volumes/Data/…`）也绕不过下面的检查
            let inHome = current.lastIndex { $0.id == home.handle.node.id }.map { current[($0 + 1)...].map(\.name) + [part] }
            // 先检查再访问
            let isAllowed = if let inHome { !PathPolicy.isOffLimits(inHome: inHome) } else { PathPolicy.isReadable(outsideHome: current.map(\.name) + [part], home: home) }
            guard isAllowed else {
                end = .unknown
                return
            }

            let place = "/" + (current.map(\.name) + [part]).joined(separator: "/")
            var st = stat()
            guard lstat(place, &st) == 0 else {
                end = [ENOENT, ENOTDIR].contains(errno) ? .broken : .unknown
                places.append(Place(id: nil, inHome: inHome))
                return
            }
            let node = FileNode(st)
            places.append(Place(id: node.id, inHome: inHome))
            guard node.kind == .symlink else {
                current.append((part, node.id))
                let canRun = node.isProgramFile && faccessat(AT_FDCWD, place, X_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0
                end = canRun ? .program(node.id) : .other
                continue
            }
            linkCount += 1
            guard linkCount <= 32, let target = Self.target(of: place) else {
                end = .unknown
                return
            }
            if target.hasPrefix("/") { current = [] }
            pending += Self.components(target)
        }
        // 上面没有模仿系统的所有细节（例如 `文件/..` 其实走不通），系统自己也能走到才算数
        if case .program(let id) = end {
            var st = stat()
            if stat(path, &st) != 0 || FileNode(st).id != id { end = .broken }
        }
    }

    /// 终点相对主目录的位置；在主目录之外为 nil
    var endInHome: [String]? { places.last?.inHome }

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
