import Foundation

public struct ManifestEntry: Hashable, Sendable {
    /// 相对处理对象本身的路径；对象自己是空字符串
    public let path: String
    public let node: FileNode
}

/// 一个处理对象的完整清单。确认时绑定它，执行前重新生成一份逐项比对。
public struct TreeManifest: Sendable {
    public let target: RelativePath
    /// 从主目录到直接上级的每一级目录。执行时重新打开路径，必须还是同一批目录。
    public let ancestors: [FileID]
    public let entries: [ManifestEntry]
    /// 占用，按实际分配块统计，与 `du` 一致
    public let allocatedBytes: Int64
    /// 预计释放，只算独占的块，偏保守
    public let reclaimableBytes: Int64
    public let fileCount: Int
    public let latestChange: Timestamp
    /// 不为空时不能处理
    public let issues: [BlockReason]

    /// 整棵子树都统计到了。为 false 时大小只是已读到的部分。
    public var isComplete: Bool {
        let partial: Set<BlockReason.Code> = [
            .unreadable, .cloudPlaceholder, .crossVolume, .tooDeep, .protectedInside, .notOwned, .locked, .changedSinceScan,
        ]
        return !issues.contains { partial.contains($0.code) }
    }

    /// 处理对象自己
    var node: FileNode { entries[0].node }

    public func hasSameContents(as other: TreeManifest) -> Bool {
        target == other.target && ancestors == other.ancestors && entries == other.entries
    }
}

/// 校验并遍历一个处理对象。只读。
struct TreeInspector {
    let home: HomeDirectory
    let policy: PathPolicy
    let userID: UInt32

    private static let maximumDepth = 100

    /// 已见过的硬链接。同一候选项的几个处理对象共用一份，跨对象的硬链接才不会重复计算。
    struct HardLinks {
        fileprivate var files: [UInt64: (seen: Int, total: Int, bytes: Int64)] = [:]
    }

    func inspect(_ target: RelativePath, expecting kind: FileNode.Kind) throws -> TreeManifest {
        var links = HardLinks()
        return try inspect(target, expecting: kind, links: &links)
    }

    /// 路径本身不合格时抛出 `Rejection`；子树内部的问题记在清单的 `issues` 里。
    func inspect(_ target: RelativePath, expecting kind: FileNode.Kind, links: inout HardLinks) throws -> TreeManifest {
        if let denial = policy.denial(for: target) { throw Rejection(denial) }

        var parent = home.handle
        var ancestors = [parent.node.id]
        let node: FileNode
        let name = target.components.last!
        do {
            for component in target.components.dropLast() {
                parent = try parent.openChild(component)
                ancestors.append(parent.node.id)
            }
            node = try parent.metadata(name)
        } catch let error as FileSystemError {
            throw Rejection(BlockReason(error))
        }
        guard node.kind == kind else { throw Rejection(BlockReason(.unexpectedKind)) }
        guard node.device == home.handle.node.device else { throw Rejection(BlockReason(.crossVolume)) }

        var walk = Walk(policy: policy, userID: userID, device: node.device, itemPath: home.path + "/" + target.description, links: links)
        if walk.record(node, path: "", in: parent, name: name) {
            do {
                try walk.visit(parent.openChild(name, expecting: node), prefix: "", depth: 1)
            } catch let error as FileSystemError {
                walk.add(BlockReason(error))
            }
        }
        links = walk.links
        return walk.manifest(for: target, ancestors: ancestors)
    }

    /// 从 `target` 移到这里的目录里现在有什么，写法和清单里的子项相同。用来核对移动之后的内容。
    /// 有读不到的、遍历途中变动的，都算核对失败。里面的绝对链接仍按原来的位置判断。
    func contents(of directory: DirectoryHandle, movedFrom target: RelativePath) throws -> [ManifestEntry] {
        var walk = Walk(policy: policy, userID: userID, device: directory.node.device, itemPath: home.path + "/" + target.description, links: HardLinks())
        try walk.visit(directory, prefix: "", depth: 1)
        if let issue = walk.issues.first { throw Rejection(issue) }
        return walk.entries
    }

    struct Rejection: Error {
        let reason: BlockReason
        init(_ reason: BlockReason) { self.reason = reason }
    }

    private struct Walk {
        let policy: PathPolicy
        let userID: UInt32
        let device: Int32
        let itemPath: String
        var links: HardLinks

        var entries: [ManifestEntry] = []
        var issues: [BlockReason] = []
        var allocated: Int64 = 0
        var reclaimable: Int64 = 0
        var fileCount = 0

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
                guard record(node, path: path, in: directory, name: name) else { continue }
                do {
                    try visit(directory.openChild(name, expecting: node), prefix: path + "/", depth: depth + 1)
                } catch let error as FileSystemError {
                    add(BlockReason(error, at: path))
                }
            }
            try directory.verifyUnchanged()
        }

        /// 记入清单并检查。返回是否可以继续进入这个目录；有问题的目录不再往里读。
        mutating func record(_ node: FileNode, path: String, in directory: DirectoryHandle, name: String) -> Bool {
            entries.append(ManifestEntry(path: path, node: node))
            let place = path.isEmpty ? nil : path

            var problems: [BlockReason.Code] = []
            if node.isCloudPlaceholder { problems.append(.cloudPlaceholder) }
            if node.device != device { problems.append(.crossVolume) }
            if node.ownerID != userID { problems.append(.notOwned) }
            if node.isLocked { problems.append(.locked) }
            if node.kind == .other { problems.append(.unknownType) }
            if node.kind == .symlink, !path.isEmpty, !linkStaysInside(path: path, name: name, in: directory) { problems.append(.linkLeavesItem) }
            for problem in problems { add(BlockReason(problem, place)) }

            if node.device == device { count(node, in: directory, name: name) }
            return node.kind == .directory && problems.isEmpty
        }

        /// 包内部常有 `Versions/Current` 这类相对链接，不算问题；指向外面的才拦。
        /// 这里是放行判断，必须能严格证明：`..` 只能出现在开头（名称后面再接 `..` 时，那个名称可能是链接），
        /// 而且退回的层数不能超出处理对象；绝对路径要求写法完全一致。
        private func linkStaysInside(path: String, name: String, in directory: DirectoryHandle) -> Bool {
            guard let target = try? directory.readLink(name) else { return false }
            let steps = pathComponents(target).filter { $0 != "." }
            let names = steps.drop { $0 == ".." }
            guard !names.contains("..") else { return false }
            if isAbsolutePath(target) { return steps.count == names.count && names.starts(with: pathComponents(itemPath)) }
            let depth = pathComponents(path).count - 1
            return steps.count - names.count <= depth
        }

        private mutating func count(_ node: FileNode, in directory: DirectoryHandle, name: String) {
            if node.kind != .directory { fileCount += 1 }

            guard node.kind != .directory, node.linkCount > 1 else {
                reclaimable += privateBytes(node, in: directory, name: name)
                allocated += node.allocatedBytes
                return
            }
            var link = links.files[node.inode] ?? (0, node.linkCount, privateBytes(node, in: directory, name: name))
            if link.seen == 0 { allocated += node.allocatedBytes }
            link.seen += 1
            // 所有链接都在候选项里，删掉才会释放
            if link.seen == link.total { reclaimable += link.bytes }
            links.files[node.inode] = link
        }

        /// 读不出独占大小时按 0 计，宁可少报
        private func privateBytes(_ node: FileNode, in directory: DirectoryHandle, name: String) -> Int64 {
            guard node.kind == .file, node.allocatedBytes > 0 else { return node.allocatedBytes }
            return min(directory.privateBytes(name) ?? 0, node.allocatedBytes)
        }

        func manifest(for target: RelativePath, ancestors: [FileID]) -> TreeManifest {
            TreeManifest(
                target: target,
                ancestors: ancestors,
                entries: entries,
                allocatedBytes: allocated,
                reclaimableBytes: reclaimable,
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
        case .offLimits: path == nil ? BlockReason(.forbiddenPath) : BlockReason(.protectedInside, path)
        case .notDirectory: BlockReason(.unexpectedKind, path)
        case .changed: BlockReason(.changedSinceScan, path)
        // 遍历途中消失也算“读不到”，由调用方重新扫描
        case .notFound, .permissionDenied, .unreadableName, .failed: BlockReason(.unreadable, path)
        }
    }
}
