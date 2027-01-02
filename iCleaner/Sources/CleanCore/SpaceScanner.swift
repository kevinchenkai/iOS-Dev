import Foundation

/// 统计主目录里各个目录占多少，供“大目录”和“空间增长”使用。只读，不提供清理。
/// 禁区不进去看，也就不算在内。
public struct SpaceScanner: Sendable {
    /// 只记到这一层，再往下的并入上级
    static let maximumDepth = 6
    /// 比这还小的目录不单独记，并入上级
    static let minimumBytes: Int64 = 1 << 20
    /// 通讯录、日历、提醒事项。一读系统就可能弹框要授权，又占不了多少，不进去看
    private static let personal = Set(["Library/Calendars", "Library/Reminders", "Library/Application Support/AddressBook"].map(normalizedName))

    /// 连元数据也不读的：禁区、`.git` 和上面这几处
    private static func isSkipped(_ path: [String]) -> Bool {
        guard path.count <= 3 else { return PathPolicy.isForbiddenName(path.last!) }
        return PathPolicy.isOffLimits(inHome: path) || personal.contains(normalizedName(path.joined(separator: "/")))
    }

    private let home: HomeDirectory
    private let now: @Sendable () -> Date

    public init(home: HomeDirectory, now: @escaping @Sendable () -> Date = { Date() }) {
        self.home = home
        self.now = now
    }

    /// 可以随时取消，取消后不产生结果。`onProgress` 给出正在看的第一、二级目录
    @concurrent
    public func scan(onProgress: (@Sendable (Int, String) -> Void)? = nil) async throws -> SpaceSnapshot {
        guard CloudFiles.disableAutomaticDownload() else { throw CleanScanner.ScanError.cloudProtectionUnavailable }
        let startedAt = now()
        var walk = Walk(onProgress: onProgress)
        let total = try walk.visit(home.handle, [])
        try Task.checkCancellation()
        let space = try? VolumeSpace.read(at: URL(filePath: home.path, directoryHint: .isDirectory))
        return SpaceSnapshot(
            takenAt: startedAt, usedBytes: space.map { $0.totalBytes - $0.availableBytes }, swapBytes: SystemStatus.swapBytes(),
            homeBytes: total, folders: walk.folders, unreadable: walk.unreadable.sorted()
        )
    }

    private struct Walk {
        let onProgress: (@Sendable (Int, String) -> Void)?
        var folders: [String: Int64] = [:]
        var unreadable: [String] = []
        /// 硬链接只算一次。按名称顺序遍历，所以每次都算在同一个地方，两次统计才能比
        private var links: Set<FileID> = []
        private var step = 0
        private var count = 0

        init(onProgress: (@Sendable (Int, String) -> Void)?) { self.onProgress = onProgress }

        /// 返回这个目录一共占多少，包括它自己
        mutating func visit(_ directory: DirectoryHandle, _ path: [String]) throws -> Int64 {
            if (1...2).contains(path.count) {
                onProgress?(step, path.joined(separator: "/"))
                step += 1
            }
            var total = directory.node.allocatedBytes
            for (name, _) in try directory.entries() {
                count += 1
                if count.isMultiple(of: 256) { try Task.checkCancellation() }
                let child = path + [name]
                guard !SpaceScanner.isSkipped(child) else { continue }
                do {
                    let node = try directory.metadata(name)
                    // 别的卷不占这里的空间；云端占位的目录不进去，免得触发下载
                    guard node.device == directory.node.device, !node.isCloudPlaceholder else { continue }
                    if node.kind == .directory {
                        guard child.count < 100 else { throw FileSystemError.failed(directory.path, code: ENAMETOOLONG) }
                        total += try visit(directory.openChild(name), child)
                    } else if node.linkCount == 1 || links.insert(node.id).inserted {
                        total += node.allocatedBytes
                    }
                } catch FileSystemError.notFound {
                    // 统计期间被删掉了
                    continue
                } catch is FileSystemError {
                    unreadable.append(child.joined(separator: "/"))
                }
            }
            if !path.isEmpty, path.count <= SpaceScanner.maximumDepth, total >= SpaceScanner.minimumBytes { folders[path.joined(separator: "/")] = total }
            return total
        }
    }
}
