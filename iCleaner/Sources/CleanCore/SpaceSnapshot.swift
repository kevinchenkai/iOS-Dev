import Foundation

/// 一次统计的结果：主目录里各个目录占多少。统计中途取消就没有结果，所以存下来的都是完整的
public struct SpaceSnapshot: Codable, Sendable, Equatable {
    /// 统计口径。禁区、层数、算法有变化时加一，口径不同的不能比
    static let currentMethod = 1

    let method: Int
    public let takenAt: Date
    /// 整个磁盘已经用掉的
    public let usedBytes: Int64?
    public let swapBytes: Int64?
    /// 统计到的全部
    public let homeBytes: Int64
    /// 相对主目录的路径，只记前几层里不太小的。上级包含下级
    let folders: [String: Int64]
    /// 读不到的位置，大小没有算进去
    public let unreadable: [String]

    init(takenAt: Date, usedBytes: Int64?, swapBytes: Int64?, homeBytes: Int64, folders: [String: Int64], unreadable: [String], method: Int = currentMethod) {
        self.method = method
        self.takenAt = takenAt
        self.usedBytes = usedBytes
        self.swapBytes = swapBytes
        self.homeBytes = homeBytes
        self.folders = folders
        self.unreadable = unreadable
    }

    /// 没有统计到的：禁区、系统、其他用户等。交换文件单独算
    public var uncountedBytes: Int64? { usedBytes.map { max($0 - homeBytes - (swapBytes ?? 0), 0) } }

    /// 某个目录到另一次统计时变了多少。两次都没单独记的返回 nil
    public func change(of path: RelativePath, to other: SpaceSnapshot) -> Int64? {
        guard method == other.method, let after = other.folders[path.description], let before = folders[path.description] else { return nil }
        return after - before
    }

    /// 大目录，从大到小，一层套一层
    public func largeFolders(atLeast minimum: Int64 = 100_000_000) -> [SpaceFolder] {
        let children = Dictionary(grouping: folders.filter { $0.value >= minimum }) { SpaceTree.parent($0.key) }
        func build(_ parent: String) -> [SpaceFolder] {
            (children[parent] ?? []).sorted { ($1.value, $0.key) < ($0.value, $1.key) }.compactMap { path, bytes in
                guard let relative = try? RelativePath(path) else { return nil }
                let inside = build(path)
                return SpaceFolder(path: relative, bytes: bytes, children: inside.isEmpty ? nil : inside)
            }
        }
        return build("")
    }
}

public struct SpaceFolder: Identifiable, Sendable, Equatable {
    public let path: RelativePath
    public let bytes: Int64
    /// 里面的大目录，没有就是 nil
    public let children: [SpaceFolder]?
    public var id: RelativePath { path }
}

private enum SpaceTree {
    static func parent(_ path: String) -> String { pathComponents(path).dropLast().joined(separator: "/") }
}

/// 两次统计之间变了多少。同一份变化只算在一个地方：能归到下级的不再算进上级
public struct SpaceGrowth: Sendable, Equatable {
    public struct Change: Identifiable, Sendable, Equatable {
        /// 为 nil 表示主目录里的零散变化
        public let path: RelativePath?
        /// 正的是变大
        public let bytes: Int64
        /// 里面还有别的目录单独列出，这里只是其余的部分
        public let isRemainder: Bool
        public let before: Int64
        public let after: Int64
        public var id: String { path?.description ?? "" }
    }

    /// 变大的在前，从多到少
    public let changes: [Change]
    public let usedChange: Int64?
    public let swapChange: Int64?
    public let homeChange: Int64
    /// 只有一次能读到的位置。它们的上级目录里说不清的部分没有列出
    public let unclear: [String]

    /// 磁盘多用的里面，没有统计到的部分
    public var uncountedChange: Int64? { usedChange.map { $0 - homeChange - (swapChange ?? 0) } }

    /// 口径不同、时间颠倒的不能比，返回 nil
    public init?(from old: SpaceSnapshot, to new: SpaceSnapshot, atLeast minimum: Int64 = 50_000_000) {
        guard old.method == new.method, old.takenAt < new.takenAt else { return nil }
        func change(_ a: Int64?, _ b: Int64?) -> Int64? { a.flatMap { a in b.map { $0 - a } } }
        usedChange = change(old.usedBytes, new.usedBytes)
        swapChange = change(old.swapBytes, new.swapBytes)
        homeChange = new.homeBytes - old.homeBytes
        unclear = Set(old.unreadable).symmetricDifference(new.unreadable).sorted()

        var doubtful: Set<String> = []
        for path in unclear {
            let parts = pathComponents(path)
            for count in 0...parts.count { doubtful.insert(parts.prefix(count).joined(separator: "/")) }
        }
        // 下级的路径一定更长，倒着走一遍，轮到上级时下级都已经算完
        let paths = Set(old.folders.keys).union(new.folders.keys)
        var explained: [String: Int64] = [:], found: [Change] = []
        for path in paths.sorted(by: { pathComponents($0).count > pathComponents($1).count }) + [""] {
            let before = path.isEmpty ? old.homeBytes : old.folders[path] ?? 0, after = path.isEmpty ? new.homeBytes : new.folders[path] ?? 0
            let inside = explained[path]
            var total = inside ?? 0
            if !doubtful.contains(path), abs(after - before - total) >= minimum {
                found.append(Change(path: try? RelativePath(path), bytes: after - before - total, isRemainder: inside != nil, before: before, after: after))
                total = after - before
            } else if inside == nil {
                continue
            }
            if !path.isEmpty { explained[SpaceTree.parent(path), default: 0] += total }
        }
        changes = found.sorted { ($1.bytes, $0.id) < ($0.bytes, $1.id) }
    }
}

/// 存在 iCleaner 自己的数据目录里的各次统计
public struct SpaceHistory: Sendable {
    /// 最多留这么多份，旧的清掉
    static let limit = 30

    /// 新的在前
    public let snapshots: [SpaceSnapshot]
    /// 读不懂的有几份
    public let damaged: Int

    public static let empty = SpaceHistory(snapshots: [], damaged: 0)

    /// 没能存下来的那次也先拿来显示
    public func adding(_ snapshot: SpaceSnapshot) -> SpaceHistory {
        SpaceHistory(snapshots: [snapshot] + snapshots.filter { $0 != snapshot }, damaged: damaged)
    }

    public static func load(from home: HomeDirectory) throws -> SpaceHistory {
        let files: [(name: String, read: () throws -> Data)]
        do { files = try AppFolder(existingIn: home).snapshots() } catch FileSystemError.notFound { files = [] }
        let snapshots = files.map { file in (try? file.read()).flatMap(decode) }
        return SpaceHistory(snapshots: snapshots.compactMap(\.self).sorted { $0.takenAt > $1.takenAt }, damaged: snapshots.count { $0 == nil })
    }

    public static func save(_ snapshot: SpaceSnapshot, in home: HomeDirectory) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let folder = try AppFolder(creatingIn: home)
        try folder.saveSnapshot(encoder.encode(snapshot), at: snapshot.takenAt)
        // 新的存好了才清旧的，清不掉也不影响这次
        try? folder.discardOldSnapshots(keeping: limit)
    }

    static func decode(_ data: Data) -> SpaceSnapshot? {
        guard let snapshot = try? JSONDecoder().decode(SpaceSnapshot.self, from: data), snapshot.homeBytes >= 0,
              snapshot.folders.allSatisfy({ (try? RelativePath($0.key)) != nil && (0...snapshot.homeBytes).contains($0.value) }) else { return nil }
        return snapshot
    }
}
