import Darwin
import Foundation

/// 唯一的清理入口。默认只演练；真正动手时逐项复核、逐项记日志。
///
/// 每一项的顺序：重新扫描所在规则并与确认时的清单比对 → 写“即将动手”的日志 →
/// 自己从主目录逐级打开并持有句柄，把整棵子树再核对一遍 → 动手 → 写结果。
/// 任何一步不确定就跳过，日志写不进去就停止。
public struct CleanExecutor: Sendable {
    public enum Mode: Sendable {
        /// 做完所有检查，不动手、不写日志
        case rehearsal
        case real
    }

    /// 真实主目录的开关。两方评审通过、轮到用户验收时才改成 true（方案 6.2），在那之前只能演练。
    /// 临时目录里的假数据不受影响。
    public static let isReleasedForRealHome = false

    public enum StartError: Error, Equatable {
        case notReleased
        case alreadyRunning
        /// 日志写不进去，没有开始
        case logUnavailable
    }

    /// 供测试在关键时刻插入改动
    enum Step: Equatable {
        case checked(ScanItem.ID)
        case moving(RelativePath)
        case removing(String)
    }

    private let environment: CleanScanner.Environment
    private var home: HomeDirectory { environment.home }
    var onStep: @Sendable (Step) -> Void = { _ in }
    var makeLog: (@Sendable (Date) throws -> any AuditSink)?

    public init(environment: CleanScanner.Environment) {
        self.environment = environment
    }

    // MARK: - 清理

    /// 处理方式由规则的分档决定，调用方不能指定。取消后做完当前这一项就停。
    @concurrent
    public func run(
        _ items: [ScanItem], mode: Mode = .rehearsal,
        onProgress: (@Sendable (Int, ScanItem) -> Void)? = nil
    ) async throws -> CleanReport {
        guard mode == .real else { return await process(items, batch: nil, onProgress: onProgress) }

        return try await inBatch { batch in
            var plan = AuditLine(.plan, at: environment.now())
            plan.kind = .clean
            plan.items = items.map(AuditLine.Item.init)
            plan.availableBytes = availableBytes()
            try batch.begin(plan)
            return await process(items, batch: batch, onProgress: onProgress)
        }
    }

    private func process(_ items: [ScanItem], batch: Batch?, onProgress: (@Sendable (Int, ScanItem) -> Void)?) async -> CleanReport {
        let before = availableBytes()
        var results: [CleanReport.Item] = []
        var wasCancelled = false
        for (index, item) in items.enumerated() {
            if Task.isCancelled { wasCancelled = true }
            guard !wasCancelled, batch?.hasFailed != true else {
                results.append(CleanReport.Item(item, .init(.notStarted)))
                continue
            }
            onProgress?(index, item)
            do {
                results.append(CleanReport.Item(item, try await handle(item, batch: batch)))
            } catch {
                // 只有取消会走到这里，这时还没有动手
                wasCancelled = true
                results.append(CleanReport.Item(item, .init(.notStarted)))
            }
        }
        let after = availableBytes()
        if let batch {
            var finish = AuditLine(.finish, at: environment.now())
            finish.availableBytes = after
            finish.cancelled = wasCancelled
            batch.record(finish)
        }
        return CleanReport(
            isRehearsal: batch == nil, items: results, availableBefore: before, availableAfter: after,
            wasCancelled: wasCancelled, logFailed: batch?.hasFailed ?? false
        )
    }

    private func handle(_ item: ScanItem, batch: Batch?) async throws(CancellationError) -> Outcome {
        func finish(_ outcome: Outcome) -> Outcome {
            batch?.record(outcome.line(for: item.id, at: environment.now()))
            return outcome
        }

        let action: CleanAction, moves: [AuditLine.Move]
        do {
            // 进程、启动入口和配置都重新读取
            if let problem = try await CleanScanner(environment: environment).recheck([item])[item.id] { return finish(.init(.skipped, problem.message)) }
            action = try self.action(for: item)
            moves = action == .trash ? try planMoves(item) : []
            if batch == nil { _ = try prepare(item, for: action) }
            try Task.checkCancellation()
        } catch let error as CancellationError {
            throw error
        } catch {
            return finish(.init(.skipped, Self.describe(error)))
        }
        guard let batch else { return .init(.wouldClean) }

        onStep(.checked(item.id))
        var start = AuditLine(.start, at: environment.now())
        start.item = item.id
        start.moves = moves.isEmpty ? nil : moves
        guard batch.record(start) else { return .init(.notStarted) }

        // 已经动手就要做完，不受取消影响：新任务不继承取消状态
        let outcome = await Task {
            do {
                let targets = try prepare(item, for: action)
                return action == .trash ? trash(targets, moves: moves) : delete(targets)
            } catch {
                return Outcome(.skipped, Self.describe(error))
            }
        }.value
        return finish(outcome)
    }

    /// 只认规则表里的分档
    private func action(for item: ScanItem) throws -> CleanAction {
        guard let rule = RuleCatalog.all.first(where: { $0.id == item.ruleID }), rule.action != .reportOnly, !item.manifests.isEmpty else {
            throw Refusal("这一项不能清理")
        }
        return rule.action
    }

    // MARK: 核对

    /// 一个处理对象，连同它直接上级目录的句柄。之后的操作都从这个句柄出发
    fileprivate struct Target {
        let manifest: TreeManifest
        let parent: DirectoryHandle
        var name: String { manifest.target.components.last! }
        var node: FileNode { manifest.node }
    }

    private func prepare(_ item: ScanItem, for action: CleanAction) throws -> [Target] {
        let targets = try item.manifests.map(prepare)
        if action == .delete { for target in targets { try Deletion(target).rehearse() } }
        return targets
    }

    private func prepare(_ manifest: TreeManifest) throws -> Target {
        let target = Target(manifest: manifest, parent: try openParent(of: manifest))
        guard case .success(let config) = environment.config() else { throw Refusal(BlockReason(.configInvalid).message) }
        let inspector = TreeInspector(home: home, policy: PathPolicy(userKept: config.keepPaths), userID: environment.userID)
        let fresh: TreeManifest
        do {
            fresh = try inspector.inspect(manifest.target, expecting: target.node.kind)
        } catch let rejection as TreeInspector.Rejection {
            throw Refusal(rejection.reason.message)
        }
        if let issue = fresh.issues.first { throw Refusal(issue.message) }
        guard fresh.hasSameContents(as: manifest) else { throw FileSystemError.changed(target.parent.path) }
        // 移动和删除都要能改上级目录；移动一个目录时，它自己也要能写
        guard target.parent.isWritable else { throw FileSystemError.permissionDenied(target.parent.path) }
        if target.node.kind == .directory, try !target.parent.openChild(target.name, expecting: target.node).isWritable {
            throw FileSystemError.permissionDenied(target.parent.path + "/" + target.name)
        }
        return target
    }

    /// 从主目录逐级打开上级目录，每一级都必须是扫描时的那个
    private func openParent(of manifest: TreeManifest) throws -> DirectoryHandle {
        var current = home.handle
        var ids = [current.node.id]
        for name in manifest.target.components.dropLast() {
            current = try current.openChild(name)
            ids.append(current.node.id)
        }
        guard ids == manifest.ancestors else { throw FileSystemError.changed(current.path) }
        return current
    }

    /// 动手前一刻再确认：路径上还是那些目录，名称下还是那个对象
    private func confirm(_ target: Target) throws {
        guard try openParent(of: target.manifest).node.id == target.parent.node.id,
              try target.parent.metadata(target.name) == target.node else { throw FileSystemError.changed(target.parent.path) }
    }

    // MARK: 进废纸篓

    /// 名称前面加上规则标题，在废纸篓里看得出是什么，隐藏文件也能显示出来
    private func planMoves(_ item: ScanItem) throws -> [AuditLine.Move] {
        do {
            try EntryPlace.checkTrash(of: home)
            var used: Set<String> = []
            return try item.manifests.map { manifest in
                let base = item.ruleTitle + " " + manifest.target.components.last!
                let name = try ([base] + (2...99).map { "\(base) \($0)" }).first { try !used.contains($0) && isFree(.trash(of: home, $0)) }
                guard let name else { throw Refusal("废纸篓里同名的太多，请先清空") }
                used.insert(name)
                return AuditLine.Move(path: manifest.target.displayPath, trashName: name, device: manifest.node.device, inode: manifest.node.inode)
            }
        } catch FileSystemError.permissionDenied {
            throw Refusal("没有权限使用废纸篓，要先给 iCleaner“完全磁盘访问权限”")
        } catch let error as FileSystemError {
            throw Refusal("废纸篓用不了：" + Self.describe(error))
        }
    }

    private func isFree(_ place: EntryPlace) throws -> Bool {
        do {
            _ = try place.metadata()
            return false
        } catch FileSystemError.notFound {
            return true
        }
    }

    private func trash(_ targets: [Target], moves: [AuditLine.Move]) -> Outcome {
        let steps = zip(targets, moves).map { target, move in
            Relocation(
                move: move, node: target.node, path: target.manifest.target,
                source: EntryPlace(target.parent, target.name), destination: .trash(of: home, move.trashName),
                confirm: { try confirm(target) }
            )
        }
        return relocate(steps, success: .trashed)
    }

    /// 一组改名，要么全部完成，要么恢复原状
    private struct Relocation {
        let move: AuditLine.Move
        let node: FileNode
        let path: RelativePath
        let source: EntryPlace
        let destination: EntryPlace
        let confirm: () throws -> Void
    }

    private func relocate(_ steps: [Relocation], success: CleanOutcome) -> Outcome {
        var done: [Relocation] = []
        do {
            for step in steps {
                try step.confirm()
                onStep(.moving(step.path))
                try moveEntry(from: step.source, to: step.destination)
                done.append(step)
                // 确认和移动之间有极短的空隙，移过去的必须还是确认过的那个
                guard try step.destination.metadata().isSameObject(as: step.node) else { throw FileSystemError.changed(step.source.directory.path) }
            }
            return Outcome(success, moves: steps.map(\.move))
        } catch {
            var stuck: [AuditLine.Move] = []
            for step in done.reversed() {
                do { try moveEntry(from: step.destination, to: step.source) } catch { stuck.append(step.move) }
            }
            return stuck.isEmpty
                ? Outcome(.failed, Self.describe(error) + (done.isEmpty ? "" : "，已恢复原状"))
                : Outcome(.partial, Self.describe(error) + "，而且有一部分没能移回原处", moves: stuck)
        }
    }

    // MARK: 直接删除

    private func delete(_ targets: [Target]) -> Outcome {
        var removed = 0
        do {
            for target in targets {
                try confirm(target)
                var deletion = Deletion(target, onStep: onStep)
                defer { removed += deletion.removed }
                try deletion.run()
            }
            return Outcome(.deleted, removedFiles: removed)
        } catch {
            return Outcome(removed == 0 ? .failed : .partial, Self.describe(error), removedFiles: removed)
        }
    }

    /// 按清单逐个删除，清单之外的一概不动；目录清空之后才移除。遇到任何不一致就停。
    private struct Deletion {
        private let target: Target
        private let onStep: (Step) -> Void
        private let children: [String: [ManifestEntry]]
        private(set) var removed = 0
        /// 已经删掉的硬链接，同一个文件剩下的链接数会跟着变
        private var removedLinks: [FileID: Int] = [:]

        init(_ target: Target, onStep: @escaping (Step) -> Void = { _ in }) {
            self.target = target
            self.onStep = onStep
            children = Dictionary(grouping: target.manifest.entries.dropFirst()) { pathComponents($0.path).dropLast().joined(separator: "/") }
        }

        /// 只检查，不删除
        func rehearse() throws {
            var copy = self
            try copy.visit(ManifestEntry(path: "", node: target.node), named: target.name, in: target.parent, removing: false)
        }

        mutating func run() throws {
            try visit(ManifestEntry(path: "", node: target.node), named: target.name, in: target.parent, removing: true)
        }

        private mutating func visit(_ entry: ManifestEntry, named name: String, in parent: DirectoryHandle, removing: Bool) throws {
            guard entry.node.kind == .directory else {
                let links = removedLinks[entry.node.id, default: 0]
                let now = try parent.metadata(name)
                guard links > 0 ? now.isSameObject(as: entry.node, removedLinks: links) : now == entry.node else {
                    throw FileSystemError.changed(parent.path)
                }
                guard removing else { return }
                onStep(.removing(entry.path))
                try parent.unlinkFile(name)
                removed += 1
                if entry.node.linkCount > 1 { removedLinks[entry.node.id] = links + 1 }
                return
            }

            let directory = try parent.openChild(name, expecting: entry.node)
            guard directory.isWritable else { throw FileSystemError.permissionDenied(directory.path) }
            let expected = (children[entry.path] ?? []).map { (name: pathComponents($0.path).last!, entry: $0) }
            guard try directory.entries().map(\.name) == expected.map(\.name) else { throw FileSystemError.changed(directory.path) }
            for child in expected { try visit(child.entry, named: child.name, in: directory, removing: removing) }
            guard removing else { return }
            onStep(.removing(entry.path))
            guard try parent.metadata(name).id == entry.node.id else { throw FileSystemError.changed(directory.path) }
            try parent.removeEmptyFolder(name)
        }
    }

    // MARK: - 放回原处

    /// 把废纸篓里的一项移回原来的位置。必须还是当时移走的那个，原位置必须空着，而且属于同一条规则。
    @concurrent
    public func restore(_ entry: CleanHistory.Entry) async throws -> CleanReport.Item {
        try await inBatch { batch in
            var plan = AuditLine(.plan, at: environment.now())
            plan.kind = .restore
            plan.source = entry.batch
            plan.items = [entry.item]
            plan.availableBytes = availableBytes()
            try batch.begin(plan)

            var outcome: Outcome
            do {
                // 上次中途退出的，只放回确实已经移走的那些
                let moves = entry.outcome == nil ? entry.moves.filter(isInTrash) : entry.moves
                guard entry.canRestore, !moves.isEmpty else { throw Refusal("这一项没有可以放回的内容") }
                let steps = try moves.map { try restoration($0, item: entry.item) }
                var start = AuditLine(.start, at: environment.now())
                start.item = entry.item.id
                start.moves = moves
                outcome = batch.record(start) ? relocate(steps, success: .restored) : Outcome(.notStarted)
            } catch {
                outcome = Outcome(.skipped, Self.describe(error))
            }
            // 没能放回时，东西还在废纸篓里，不算这一批移动的
            if outcome.outcome != .restored, outcome.outcome != .partial { outcome.moves = [] }
            batch.record(outcome.line(for: entry.item.id, at: environment.now()))
            batch.record(AuditLine(.finish, at: environment.now()))
            return CleanReport.Item(entry.item, outcome)
        }
    }

    private func isInTrash(_ move: AuditLine.Move) -> Bool {
        (try? EntryPlace.trash(of: home, move.trashName).metadata())?.id == move.id
    }

    private func restoration(_ move: AuditLine.Move, item: AuditLine.Item) throws -> Relocation {
        // 日志只是数据，不能凭它把东西放到任意位置
        let parts = pathComponents(move.path, omittingEmpty: false)
        guard parts.first == "~", let path = try? RelativePath(Array(parts.dropFirst())),
              let rule = RuleCatalog.all.first(where: { $0.action == .trash && item.id == $0.id + "/" + item.name }),
              path.components.count > rule.root.components.count, path.components.starts(with: rule.root.components),
              PathPolicy().denial(for: path) == nil else { throw Refusal("记录里的原位置不对") }

        let place = EntryPlace.trash(of: home, move.trashName)
        let node: FileNode
        do { node = try place.metadata() } catch FileSystemError.notFound { throw Refusal("废纸篓里已经没有了") }
        guard node.id == move.id else { throw Refusal("废纸篓里的已经不是当时那个") }
        let parent: DirectoryHandle, folder = path.components.dropLast()
        do { parent = try home.handle.openDescendant(folder) } catch FileSystemError.notFound { throw Refusal("原来的上级目录已经不在了") }
        let original = EntryPlace(parent, path.components.last!)
        guard try isFree(original) else { throw Refusal("原位置已经有同名的内容") }
        return Relocation(move: move, node: node, path: path, source: place, destination: original) {
            guard try place.metadata() == node, try home.handle.openDescendant(folder).node.id == parent.node.id else { throw FileSystemError.changed(place.directory.path) }
        }
    }

    // MARK: - 批次

    /// 一批的日志。写失败之后不再写，也不再处理后面的项
    private final class Batch {
        private let log: any AuditSink
        private(set) var hasFailed = false

        init(log: any AuditSink) { self.log = log }

        func begin(_ plan: AuditLine) throws {
            guard record(plan) else { throw StartError.logUnavailable }
        }

        @discardableResult
        func record(_ line: AuditLine) -> Bool {
            guard !hasFailed else { return false }
            do { try log.append(line) } catch { hasFailed = true }
            return !hasFailed
        }
    }

    /// 拿到执行锁、准备好日志之后才开始
    private func inBatch<Result>(_ body: (Batch) async throws -> Result) async throws -> Result {
        guard canCleanForReal else { throw StartError.notReleased }
        let lock: ExclusiveLock?, batch: Batch
        do {
            let folder = try AppFolder(creatingIn: home)
            lock = try folder.lock()
            guard lock != nil else { throw StartError.alreadyRunning }
            // 删不掉旧日志不影响清理
            try? folder.discardOldLogs(now: environment.now())
            batch = Batch(log: try makeLog?(environment.now()) ?? folder.newLog(at: environment.now()))
        } catch let error as StartError {
            throw error
        } catch {
            throw StartError.logUnavailable
        }
        defer { withExtendedLifetime(lock) {} }
        return try await body(batch)
    }

    public var canCleanForReal: Bool { Self.isReleasedForRealHome || !isRealHome }

    /// 当前用户的真实主目录。认不准时当作是
    var isRealHome: Bool {
        guard let entry = getpwuid(getuid()), let real = try? HomeDirectory(path: String(cString: entry.pointee.pw_dir)) else { return true }
        return real.handle.node.id == home.handle.node.id
    }

    private func availableBytes() -> Int64? {
        try? VolumeSpace.read(at: URL(filePath: home.path, directoryHint: .isDirectory)).availableBytes
    }

    // MARK: - 说明文字

    private struct Refusal: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// 错误里带完整路径，只取原因
    private static func describe(_ error: any Error) -> String {
        switch error {
        case let refusal as Refusal: refusal.message
        case FileSystemError.changed: "刚刚发生了变化，请重新扫描"
        case FileSystemError.notFound: "已经不在了"
        case FileSystemError.permissionDenied: "没有权限修改"
        case FileSystemError.isSymlink, FileSystemError.notDirectory: "路径里有目录被换掉了"
        case FileSystemError.failed(_, EBUSY): "有文件正被别的程序打开"
        case FileSystemError.failed(_, ENOTEMPTY): "里面刚出现了新文件"
        case FileSystemError.failed(_, EEXIST): "目标位置已经有同名的内容"
        case FileSystemError.failed(_, let code): "系统错误 \(code)"
        default: "无法确认状态"
        }
    }

    fileprivate struct Outcome {
        let outcome: CleanOutcome
        let message: String?
        var moves: [AuditLine.Move]
        let removedFiles: Int

        init(_ outcome: CleanOutcome, _ message: String? = nil, moves: [AuditLine.Move] = [], removedFiles: Int = 0) {
            self.outcome = outcome
            self.message = message
            self.moves = moves
            self.removedFiles = removedFiles
        }

        func line(for item: ScanItem.ID, at time: Date) -> AuditLine {
            var line = AuditLine(.result, at: time)
            line.item = item
            line.outcome = outcome
            line.message = message
            line.moves = moves.isEmpty ? nil : moves
            line.removedFiles = removedFiles == 0 ? nil : removedFiles
            return line
        }
    }
}

/// 一批清理或演练的结果
public struct CleanReport: Sendable {
    public struct Item: Identifiable, Sendable {
        public let item: AuditLine.Item
        public let outcome: CleanOutcome
        public let message: String?
        public let moves: [AuditLine.Move]
        public let removedFiles: Int
        public var id: String { item.id }

        fileprivate init(_ item: ScanItem, _ outcome: CleanExecutor.Outcome) { self.init(AuditLine.Item(item), outcome) }

        fileprivate init(_ item: AuditLine.Item, _ outcome: CleanExecutor.Outcome) {
            self.item = item
            self.outcome = outcome.outcome
            message = outcome.message
            moves = outcome.moves
            removedFiles = outcome.removedFiles
        }
    }

    public let isRehearsal: Bool
    public let items: [Item]
    public let availableBefore: Int64?
    public let availableAfter: Int64?
    public let wasCancelled: Bool
    /// 日志中途写不进去，后面的没有处理
    public let logFailed: Bool
}

private extension ScanItem {
    var ruleTitle: String { RuleCatalog.all.first { $0.id == ruleID }?.title ?? ruleID }
}

private extension AuditLine.Item {
    init(_ item: ScanItem) {
        self.init(
            id: item.id, title: item.ruleTitle, name: item.name,
            action: RuleCatalog.all.first { $0.id == item.ruleID }?.action ?? .reportOnly,
            paths: item.paths.map(\.displayPath), allocatedBytes: item.allocatedBytes,
            reclaimableBytes: item.reclaimableBytes, fileCount: item.fileCount
        )
    }
}
