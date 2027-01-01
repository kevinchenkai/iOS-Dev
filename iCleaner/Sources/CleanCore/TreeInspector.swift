import Foundation

public struct ManifestEntry: Hashable, Sendable {
    /// 相对处理对象本身的路径；对象自己是空字符串
    public let path: String
    public let node: FileNode
}

/// 一个处理对象的完整清单。确认时绑定它，执行前重新生成一份逐项比对。
public struct TreeManifest: Sendable {
    public let target: RelativePath
    public let entries: [ManifestEntry]
    /// 占用，按实际分配块统计，与 `du` 一致
    public let allocatedBytes: Int64
    /// 预计释放，只算独占的块，偏保守
    public let reclaimableBytes: Int64
    public let fileCount: Int
    public let latestChange: Timestamp
    /// 不为空时不能处理
    public let issues: [BlockReason]

    public func hasSameContents(as other: TreeManifest) -> Bool {
        target == other.target && entries == other.entries
    }
}

/// 校验并遍历一个处理对象。只读。
struct TreeInspector {
    let home: HomeDirectory
    let policy: PathPolicy
    let userID: UInt32

    private static let maximumDepth = 100

    /// 路径本身不合格时抛出 `Rejection`；子树内部的问题记在清单的 `issues` 里。
    func inspect(_ target: RelativePath, expecting kind: FileNode.Kind) throws -> TreeManifest {
        if let denial = policy.denial(for: target) { throw Rejection(denial) }

        let parent: DirectoryHandle
        let node: FileNode
        let name = target.components.last!
        do {
            parent = try home.handle.openDescendant(target.components.dropLast())
            node = try parent.metadata(name)
        } catch let error as FileSystemError {
            throw Rejection(BlockReason(error))
        }
        guard node.kind == kind else { throw Rejection(BlockReason(.unexpectedKind)) }
        guard node.device == home.handle.node.device else { throw Rejection(BlockReason(.crossVolume)) }

        var walk = Walk(policy: policy, userID: userID, device: node.device)
        walk.record(node, path: "", in: parent, name: name)
        if kind == .directory, !node.isCloudPlaceholder {
            do {
                try walk.visit(parent.openChild(name), prefix: "", depth: 1)
            } catch let error as FileSystemError {
                walk.add(BlockReason(error))
            }
        }
        return walk.manifest(for: target)
    }

    struct Rejection: Error {
        let reason: BlockReason
        init(_ reason: BlockReason) { self.reason = reason }
    }

    private struct Walk {
        let policy: PathPolicy
        let userID: UInt32
        let device: Int32

        var entries: [ManifestEntry] = []
        var issues: [BlockReason] = []
        var allocated: Int64 = 0
        var reclaimable: Int64 = 0
        var fileCount = 0
        /// 有多个硬链接的文件：已见到几个，以及全部见到后能释放多少
        var hardLinks: [UInt64: (seen: Int, total: Int, bytes: Int64)] = [:]

        mutating func add(_ reason: BlockReason) {
            // 同类问题只留第一条，避免清单过长
            if !issues.contains(where: { $0.code == reason.code }) { issues.append(reason) }
        }

        mutating func visit(_ directory: DirectoryHandle, prefix: String, depth: Int) throws {
            try Task.checkCancellation()
            guard depth <= TreeInspector.maximumDepth else { return add(BlockReason(.tooDeep)) }

            for name in try directory.entryNames() {
                if entries.count.isMultiple(of: 256) { try Task.checkCancellation() }
                let path = prefix + name
                let node: FileNode
                do {
                    node = try directory.metadata(name)
                } catch let error as FileSystemError {
                    add(BlockReason(error, at: path))
                    continue
                }
                record(node, path: path, in: directory, name: name)

                guard node.kind == .directory, !node.isCloudPlaceholder, node.device == device else { continue }
                do {
                    try visit(directory.openChild(name), prefix: path + "/", depth: depth + 1)
                } catch let error as FileSystemError {
                    add(BlockReason(error, at: path))
                }
            }
        }

        mutating func record(_ node: FileNode, path: String, in directory: DirectoryHandle, name: String) {
            entries.append(ManifestEntry(path: path, node: node))
            let place = path.isEmpty ? nil : path

            if !path.isEmpty, policy.isForbiddenName(name) { add(BlockReason(.protectedInside, path)) }
            if node.isCloudPlaceholder { add(BlockReason(.cloudPlaceholder, place)) }
            if node.device != device { return add(BlockReason(.crossVolume, place)) }
            if node.ownerID != userID { add(BlockReason(.notOwned, place)) }
            if node.isLocked { add(BlockReason(.locked, place)) }
            if node.kind == .other { add(BlockReason(.unknownType, place)) }
            if node.kind != .directory { fileCount += 1 }

            if node.kind != .directory, node.linkCount > 1 {
                if let known = hardLinks[node.inode] {
                    hardLinks[node.inode] = (known.seen + 1, known.total, known.bytes)
                    return
                }
                hardLinks[node.inode] = (1, node.linkCount, privateBytes(node, in: directory, name: name))
            } else {
                reclaimable += privateBytes(node, in: directory, name: name)
            }
            allocated += node.allocatedBytes
        }

        /// 读不出独占大小时按 0 计，宁可少报
        private func privateBytes(_ node: FileNode, in directory: DirectoryHandle, name: String) -> Int64 {
            guard node.kind == .file, node.allocatedBytes > 0 else { return node.allocatedBytes }
            return min(directory.privateBytes(name) ?? 0, node.allocatedBytes)
        }

        func manifest(for target: RelativePath) -> TreeManifest {
            let complete = hardLinks.values.filter { $0.seen == $0.total }.reduce(Int64(0)) { $0 + $1.bytes }
            return TreeManifest(
                target: target,
                entries: entries,
                allocatedBytes: allocated,
                reclaimableBytes: reclaimable + complete,
                fileCount: fileCount,
                latestChange: entries.map(\.node.latestChange).max()!,
                issues: issues
            )
        }
    }
}

extension BlockReason {
    init(_ error: FileSystemError, at path: String? = nil) {
        self = switch error {
        case .isSymlink: BlockReason(.symlinkInPath, path)
        case .crossesVolume: BlockReason(.crossVolume, path)
        case .notDirectory: BlockReason(.unexpectedKind, path)
        // 遍历途中消失也算“读不到”，由调用方重新扫描
        case .notFound, .permissionDenied, .unreadableName, .failed: BlockReason(.unreadable, path)
        }
    }
}
