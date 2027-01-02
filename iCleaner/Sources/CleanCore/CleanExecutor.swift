import Darwin
import Foundation

/// 唯一的清理入口。默认只演练；真正动手时逐项复核、逐项记日志。
///
/// 每一项的顺序：拿配置锁 → 重新扫描所在规则并与确认时的清单比对 → 写“即将动手”的日志 →
/// 自己从主目录逐级打开并持有句柄，把整棵子树再核对一遍 → 快速复查进程、启动入口和配置 → 动手 → 写结果。
/// 移动之后还要核对移过去的内容；退回和放回只动能确认身份的那个。
/// 任何一步不确定就跳过，日志写不进去就停止。
public struct CleanExecutor: Sendable {
    public enum Mode: Sendable {
        /// 做完所有检查，不动手、不写日志
        case rehearsal
        case real
    }

    /// 真实主目录放行的规则，没放行的连演练都不通过。临时目录里的假数据不受影响。
    /// 移入废纸篓的全部放行（用户 2027-01-01 同意）；直接删除无法撤销，要用户单独同意并验收后才能加进来（方案 6.2）。
    static let releasedForRealHome = Set(RuleCatalog.all.filter { $0.action == .trash }.map(\.id))

    public enum StartError: Error, Equatable {
        case notReleased
        case alreadyRunning
        /// 日志写不进去，没有开始
        case logUnavailable
    }

    /// 供测试在关键时刻插入改动
    enum Step: Equatable {
        case checked(ScanItem.ID)
        /// 全部核对完，马上动手
        case ready(ScanItem.ID)
        case moving(RelativePath)
        case moved(RelativePath)
        case removing(String)
    }

    private let environment: CleanScanner.Environment
    private var home: HomeDirectory { environment.home }
    /// 当前用户的真实主目录，认不准时当作是。创建时就定下来，执行途中不会改口
    let isRealHome: Bool
    var onStep: @Sendable (Step) -> Void = { _ in }
    var makeLog: (@Sendable (Date) throws -> any AuditSink)?
    /// 供测试把假主目录当作真实的，只会更严
    var treatsAsRealHome = false

    public init(environment: CleanScanner.Environment) {
        self.environment = environment
        isRealHome = Self.isRealHome(environment.home)
    }

    // MARK: - 清理

    /// 处理方式由规则的分档决定，调用方不能指定。取消后做完当前这一项就停。
    @concurrent
    public func run(
        _ items: [ScanItem], mode: Mode = .rehearsal,
        onProgress: (@Sendable (Int, ScanItem) -> Void)? = nil
    ) async throws -> CleanReport {
        guard mode == .real else { return await process(items, batch: nil, onProgress: onProgress) }

        return try await inBatch(.clean, items.map(AuditLine.Item.init)) { await process(items, batch: $0, onProgress: onProgress) }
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

        let action: CleanAction, moves: [AuditLine.Move], config: RuleConfig, lock: ExclusiveLock?
        do {
            // 做完这一项才放开配置锁：“始终保留”要么赶在前面生效，要么等这一项做完再保存。
            // 等锁的时候外面可能会变，所以拿到之后才能开始判断
            lock = batch == nil ? nil : try await lockConfig()
            // 进程、启动入口和配置都重新读取
            let review = try CleanScanner(environment: environment).review([item])
            if let problem = review.problems[item.id] { return finish(.init(.skipped, problem.message)) }
            config = review.config
            action = try self.action(for: item)
            moves = action == .trash ? try planMoves(item) : []
            if batch == nil { _ = try prepare(item, for: action, config) }
            try Task.checkCancellation()
        } catch let error as CancellationError {
            throw error
        } catch {
            return finish(.init(.skipped, Self.describe(error)))
        }
        defer { withExtendedLifetime(lock) {} }
        guard let batch else { return .init(.wouldClean) }

        onStep(.checked(item.id))
        var start = AuditLine(.start, at: environment.now())
        start.item = item.id
        start.moves = moves.isEmpty ? nil : moves
        guard batch.record(start) else { return .init(.notStarted) }

        // 已经动手就要做完，不受取消影响：新任务不继承取消状态
        let outcome = await Task {
            do {
                let targets = try prepare(item, for: action, config)
                onStep(.ready(item.id))
                return action == .trash ? trash(item, targets, moves: moves, config) : delete(item, targets, config)
            } catch {
                return Outcome(.skipped, Self.describe(error))
            }
        }.value
        return finish(outcome)
    }

    /// 正在保存设置时稍等一下，等太久就跳过这一项。可以取消
    private func lockConfig() async throws -> ExclusiveLock {
        let folder = try AppFolder(existingIn: home)
        for _ in 0..<20 {
            if let lock = try folder.lockConfig(waits: false) { return lock }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Refusal("设置正在被修改，请稍后再试")
    }

    /// 只认规则表里的分档。演练和动手都从这里决定处理方式，没放行的到不了后面
    private func action(for item: ScanItem) throws -> CleanAction {
        guard let rule = RuleCatalog.all.first(where: { $0.id == item.ruleID }), rule.action != .reportOnly, !item.manifests.isEmpty else {
            throw Refusal("这一项不能清理")
        }
        guard !isRestricted || Self.releasedForRealHome.contains(rule.id) else { throw Refusal("这一类还没有开放真实清理") }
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

    /// `config` 是复核时用的那份配置
    private func prepare(_ item: ScanItem, for action: CleanAction, _ config: RuleConfig) throws -> [Target] {
        let targets = try item.manifests.map { try prepare($0, config) }
        if action == .delete { for target in targets { try Deletion(target).rehearse() } }
        return targets
    }

    private func prepare(_ manifest: TreeManifest, _ config: RuleConfig) throws -> Target {
        let target = Target(manifest: manifest, parent: try openParent(of: manifest))
        try checkConfig(config)
        let inspector = inspector(config)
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

    /// 核对内容要花时间，这期间可能有人启动了程序、切换了版本，手动编辑配置又不会等锁，
    /// 所以每次动手前一刻都要再问一次。位置放在最后确认，前面几步也要花时间。`moved` 是这一组里已经移走的
    private func lastCheck(_ item: ScanItem, _ target: Target, _ config: RuleConfig, moved: ArraySlice<Target> = []) throws {
        if let problem = try CleanScanner(environment: environment).lastMomentProblem(with: item) { throw Refusal(problem.message) }
        try checkConfig(config)
        // 移走的又出现了，说明有程序在重新安装，剩下的可能正要用到
        for other in moved where try !isFree(EntryPlace(other.parent, other.name)) { throw FileSystemError.changed(other.parent.path) }
        try confirmParent(target)
        guard try target.parent.metadata(target.name) == target.node else { throw FileSystemError.changed(target.parent.path) }
    }

    /// 停用规则、延长静置时间、多留几个版本，都可能让这一项不该再清，所以有任何变化都不动
    private func checkConfig(_ config: RuleConfig) throws {
        guard case .success(config) = environment.config() else { throw Refusal("设置刚刚改过，请重新扫描") }
    }

    private func inspector(_ config: RuleConfig) -> TreeInspector {
        TreeInspector(home: home, policy: PathPolicy(userKept: config.keepPaths), userID: environment.userID)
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

    /// 路径上还是那些目录。光有句柄不够：上级目录被挪到别处之后，句柄仍然能用
    private func confirmParent(_ target: Target) throws {
        guard try openParent(of: target.manifest).node.id == target.parent.node.id else { throw FileSystemError.changed(target.parent.path) }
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

    private func trash(_ item: ScanItem, _ targets: [Target], moves: [AuditLine.Move], _ config: RuleConfig) -> Outcome {
        let steps = zip(targets.indices, moves).map { index, move in
            let target = targets[index]
            let destination = EntryPlace.trash(of: home, move.trashName)
            return Relocation(
                move: move, node: target.node, path: target.manifest.target, source: EntryPlace(target.parent, target.name), destination: destination,
                // 移前一个的时候，这一个里面可能又变了，所以轮到谁就把谁整棵再核对一遍
                confirm: { _ = try prepare(target.manifest, config) },
                isAllowed: { try lastCheck(item, target, config, moved: targets.prefix(index)) },
                // 核对和移动之间还有极短的空隙，移过去之后，原来的位置和里面的内容都要再核对
                verify: {
                    try confirmParent(target)
                    guard target.node.kind == .directory else { return }
                    guard try inspector(config).contents(of: destination.openDirectory(), movedFrom: target.manifest.target) == Array(target.manifest.entries.dropFirst()) else {
                        throw FileSystemError.changed(target.parent.path)
                    }
                }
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
        /// 动手前一刻的最后检查，不遍历内容
        let isAllowed: () throws -> Void
        let verify: () throws -> Void
    }

    private func relocate(_ steps: [Relocation], success: CleanOutcome) -> Outcome {
        var done: [Relocation] = []
        do {
            for step in steps {
                try step.confirm()
                onStep(.moving(step.path))
                try step.isAllowed()
                guard try step.source.metadata() == step.node else { throw FileSystemError.changed(step.source.directory.path) }
                try moveEntry(from: step.source, to: step.destination)
                done.append(step)
                onStep(.moved(step.path))
                guard try step.destination.metadata().isSameObject(as: step.node) else { throw FileSystemError.changed(step.source.directory.path) }
                try step.verify()
            }
            return Outcome(success, moves: steps.map(\.move))
        } catch {
            return undo(done, after: error)
        }
    }

    /// 倒着退回去。只动能确认是刚移走的那个；名称下换成了别的东西时，说不清是谁的，原样留着
    private func undo(_ done: [Relocation], after error: any Error) -> Outcome {
        var left: [AuditLine.Move] = [], replaced: [AuditLine.Move] = []
        for step in done.reversed() {
            func isThere(_ place: EntryPlace) -> Bool { (try? place.metadata().id) == step.node.id }
            guard isThere(step.destination) else { replaced.append(step.move); continue }
            do { try moveEntry(from: step.destination, to: step.source) } catch { left.append(step.move); continue }
            if !isThere(step.source) { replaced.append(step.move) }
        }
        var message = Self.describe(error)
        guard !left.isEmpty || !replaced.isEmpty else { return Outcome(.failed, message + (done.isEmpty ? "" : "，已恢复原状")) }
        if !left.isEmpty { message += "，而且有一部分没能移回去" }
        if !replaced.isEmpty {
            message += "，而且有内容对不上了，没有再动，请自己核对：" + replaced.map { "\($0.path)（废纸篓里叫“\($0.trashName)”）" }.joined(separator: "、")
        }
        return Outcome(.partial, message, moves: done.map(\.move).filter { left.contains($0) || replaced.contains($0) })
    }

    // MARK: 直接删除

    private func delete(_ item: ScanItem, _ targets: [Target], _ config: RuleConfig) -> Outcome {
        var removed = 0, hasChanged = false
        do {
            for target in targets {
                var deletion = Deletion(target, onStep: onStep)
                try lastCheck(item, target, config)
                defer {
                    removed += deletion.removed
                    hasChanged = hasChanged || deletion.hasChanged
                }
                try deletion.run()
            }
            return Outcome(.deleted, removedFiles: removed)
        } catch {
            return Outcome(hasChanged ? .partial : .failed, Self.describe(error), removedFiles: removed)
        }
    }

    /// 按清单逐个删除，清单之外的一概不动；目录清空之后才移除。遇到任何不一致就停。
    private struct Deletion {
        private let target: Target
        private let onStep: (Step) -> Void
        private let children: [String: [ManifestEntry]]
        /// 删掉的文件数，不含目录
        private(set) var removed = 0
        /// 只移除了空目录也算动过
        private(set) var hasChanged = false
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
                hasChanged = true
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
            hasChanged = true
        }
    }

    // MARK: - 放回原处

    /// 把废纸篓里的一项移回原来的位置。必须还是当时移走的那个，原位置必须空着。
    /// 一组里有的已经在原处时，只移还在废纸篓里的；有的找不到了就都不动。
    @concurrent
    public func restore(_ entry: CleanHistory.Entry) async throws -> CleanReport {
        try await inBatch(.restore, [entry.item], source: entry.batch) { batch in
            let before = availableBytes()
            let outcome = restore(entry.id, batch: batch)
            batch.record(outcome.line(for: entry.item.id, at: environment.now()))
            batch.record(AuditLine(.finish, at: environment.now()))
            return CleanReport(
                isRehearsal: false, items: [CleanReport.Item(entry.item, outcome)], availableBefore: before, availableAfter: availableBytes(),
                wasCancelled: false, logFailed: batch.hasFailed
            )
        }
    }

    private func restore(_ id: CleanHistory.Entry.ID, batch: Batch) -> Outcome {
        do {
            // 界面上的可能已经过时，以重新读出来、核对过的记录为准
            guard let entry = try CleanHistory.load(from: home).entry(id) else { throw Refusal("找不到这条清理记录") }
            switch entry.recovery {
            case .possible: break
            case .nothing: throw Refusal("这一项没有可以放回的内容")
            case .done: throw Refusal("已经在原处了")
            case .lost: throw Refusal("有内容已经不在废纸篓里了")
            case .superseded: throw Refusal("后来又清理过一次，要用后来那条记录放回")
            case .unknown: throw Refusal("看不到东西现在在哪，可能没有权限")
            }
            let moves = entry.waiting
            let steps = try moves.map(restoration)
            var start = AuditLine(.start, at: environment.now())
            start.item = entry.item.id
            start.moves = moves
            guard batch.record(start) else { return Outcome(.notStarted) }

            let outcome = relocate(steps, success: .restored)
            // 整组都在原处才算放回
            guard outcome.outcome != .restored || entry.moves.allSatisfy({ $0.whereabouts(in: home) == .original }) else {
                return Outcome(.partial, "有一部分不在原处，请自己核对", moves: moves)
            }
            return outcome
        } catch {
            return Outcome(.skipped, Self.describe(error))
        }
    }

    private func restoration(_ move: AuditLine.Move) throws -> Relocation {
        guard let path = RelativePath(displayPath: move.path) else { throw Refusal("记录里的原位置不对") }
        let place = EntryPlace.trash(of: home, move.trashName)
        let node = try place.metadata()
        guard node.id == move.id else { throw Refusal("废纸篓里的已经不是当时那个") }
        let parent: DirectoryHandle, folder = path.components.dropLast()
        do { parent = try home.handle.openDescendant(folder) } catch FileSystemError.notFound { throw Refusal("原来的上级目录已经不在了") }
        let original = EntryPlace(parent, path.components.last!)
        guard try isFree(original) else { throw Refusal("原位置已经有同名的内容") }
        return Relocation(
            move: move, node: node, path: path, source: place, destination: original,
            confirm: { guard try home.handle.openDescendant(folder).node.id == parent.node.id else { throw FileSystemError.changed(parent.path) } },
            isAllowed: {}, verify: {}
        )
    }

    // MARK: - 批次

    /// 一批的日志。写失败之后不再写，也不再处理后面的项
    private final class Batch {
        private let log: any AuditSink
        private(set) var hasFailed = false

        init(log: any AuditSink) { self.log = log }

        @discardableResult
        func record(_ line: AuditLine) -> Bool {
            guard !hasFailed else { return false }
            do { try log.append(line) } catch { hasFailed = true }
            return !hasFailed
        }
    }

    /// 拿到执行锁、写好计划之后才开始
    private func inBatch<Result>(
        _ kind: AuditLine.Kind, _ items: [AuditLine.Item], source: String? = nil, _ body: (Batch) async throws -> Result
    ) async throws -> Result {
        guard canCleanForReal else { throw StartError.notReleased }
        // 日志的文件名和计划用同一个时间，以后据此确认是自己写的
        let now = environment.now()
        var plan = AuditLine(.plan, at: now)
        plan.kind = kind
        plan.items = items
        plan.source = source
        plan.availableBytes = availableBytes()

        let lock: ExclusiveLock?, batch: Batch
        do {
            let folder = try AppFolder(creatingIn: home)
            lock = try folder.lock()
            guard lock != nil else { throw StartError.alreadyRunning }
            let history = try CleanHistory.load(from: home)
            plan.sequence = history.nextSequence
            guard plan.sequence != nil else { throw StartError.logUnavailable }
            batch = Batch(log: try makeLog?(now) ?? folder.newLog(at: now))
            guard batch.record(plan) else { throw StartError.logUnavailable }
            // 新日志能用了才清旧的。清不掉不影响清理
            try? folder.discardOldLogs(history.expendable, now: now)
        } catch let error as StartError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw StartError.logUnavailable
        }
        defer { withExtendedLifetime(lock) {} }
        return try await body(batch)
    }

    /// 只能清理放行的规则
    private var isRestricted: Bool { isRealHome || treatsAsRealHome }

    public var canCleanForReal: Bool { !isRestricted || !Self.releasedForRealHome.isEmpty }

    /// 有没有权限使用废纸篓。因为别的原因用不了时，演练会说明
    public var hasTrashAccess: Bool {
        do { try EntryPlace.checkTrash(of: home) } catch FileSystemError.permissionDenied { return false } catch {}
        return true
    }

    private static func isRealHome(_ home: HomeDirectory) -> Bool {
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
        case let rejection as TreeInspector.Rejection: rejection.reason.message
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

extension AuditLine.Item {
    init(_ item: ScanItem) {
        self.init(
            id: item.id, title: item.ruleTitle, name: item.name,
            action: RuleCatalog.all.first { $0.id == item.ruleID }?.action ?? .reportOnly,
            paths: item.paths.map(\.displayPath), allocatedBytes: item.allocatedBytes,
            reclaimableBytes: item.reclaimableBytes, fileCount: item.fileCount
        )
    }
}
