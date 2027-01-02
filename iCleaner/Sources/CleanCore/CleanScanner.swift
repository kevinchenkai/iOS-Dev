import Foundation

/// 规则引擎：选出候选项，逐个校验并统计大小。整个类型只读，没有任何修改文件的能力。
public struct CleanScanner: Sendable {
    public struct Environment: Sendable {
        public var home: HomeDirectory
        /// 查找启动入口的目录，绝对路径
        public var launcherDirectories: [String]
        public var processes: any ProcessProvider
        public var config: @Sendable () -> Result<RuleConfig, RuleConfig.Invalid>
        public var now: @Sendable () -> Date
        public var userID: UInt32

        public init(
            home: HomeDirectory,
            launcherDirectories: [String],
            processes: any ProcessProvider,
            config: (@Sendable () -> Result<RuleConfig, RuleConfig.Invalid>)? = nil,
            now: @escaping @Sendable () -> Date = { Date() },
            userID: UInt32 = getuid()
        ) {
            self.home = home
            self.launcherDirectories = launcherDirectories
            self.processes = processes
            self.config = config ?? { RuleConfig.load(from: home) }
            self.now = now
            self.userID = userID
        }

        /// 当前用户的真实环境
        public static func live() throws -> Environment {
            let home = try HomeDirectory()
            return Environment(
                home: home,
                launcherDirectories: [home.path + "/.local/bin", home.path + "/.grok/bin", "/opt/homebrew/bin", "/usr/local/bin"],
                processes: SystemProcessProvider()
            )
        }
    }

    public enum ScanError: Error {
        /// 关不掉云端文件自动下载时不扫描
        case cloudProtectionUnavailable
    }

    private let environment: Environment

    public init(environment: Environment) {
        self.environment = environment
    }

    @concurrent
    public func scan(
        rules: [CleanRule] = RuleCatalog.all,
        onProgress: (@Sendable (Int, CleanRule) -> Void)? = nil
    ) async throws -> ScanReport {
        try scan(rules: rules, only: nil, onProgress: onProgress)
    }

    /// `only` 不为 nil 时只遍历这些项，其余的不列出；哪些版本要保留仍按整条规则判断
    private func scan(rules: [CleanRule], only: Set<ScanItem.ID>?, onProgress: (@Sendable (Int, CleanRule) -> Void)? = nil) throws -> ScanReport {
        try Task.checkCancellation()
        guard CloudFiles.disableAutomaticDownload() else { throw ScanError.cloudProtectionUnavailable }
        let clock = ContinuousClock()
        let start = clock.now
        let pass = Pass(environment: environment)

        var results: [RuleResult] = []
        for (index, rule) in rules.enumerated() {
            try Task.checkCancellation()
            onProgress?(index, rule)
            results.append(try pass.scan(rule, only: only))
        }
        try Task.checkCancellation()
        return ScanReport(
            startedAt: pass.now, duration: clock.now - start,
            configProblem: pass.configProblem, unreadableProcesses: pass.snapshot.isComplete ? nil : pass.snapshot.unreadable,
            config: pass.config, results: results
        )
    }

    /// 执行前复核：重新扫描涉及的规则（进程、启动入口、配置都重新读取），与确认时的清单逐项比对。
    /// 返回不能继续的项和原因；没有出现在结果里的项表示没有变化。
    ///
    /// 通过复核不等于可以按路径直接动手：返回之后路径仍可能被替换。执行入口必须逐组复核，
    /// 并自己从主目录逐级打开，核对 `ancestors` 和每个条目仍与清单一致（见方案 4.1）。
    @concurrent
    public func recheck(_ approved: [ScanItem]) async throws -> [ScanItem.ID: BlockReason] {
        try review(approved).problems
    }

    /// 复核，并返回这次判断所依据的配置。动手前要确认配置还是这一份，否则刚收紧的设置会被漏掉
    func review(_ approved: [ScanItem]) throws -> (problems: [ScanItem.ID: BlockReason], config: RuleConfig) {
        let ruleIDs = Set(approved.map(\.ruleID))
        let report = try scan(rules: RuleCatalog.all.filter { ruleIDs.contains($0.id) }, only: Set(approved.map(\.id)))
        let fresh = Dictionary(uniqueKeysWithValues: report.results.flatMap(\.items).map { ($0.id, $0) })

        var problems: [ScanItem.ID: BlockReason] = [:]
        for item in approved {
            guard let now = fresh[item.id] else {
                problems[item.id] = BlockReason(.changedSinceScan)
                continue
            }
            if now.state != .ready {
                problems[item.id] = now.reasons.first ?? BlockReason(.changedSinceScan)
            } else if item.state != .ready || now.manifests.count != item.manifests.count
                || !zip(now.manifests, item.manifests).allSatisfy({ $0.hasSameContents(as: $1) }) {
                problems[item.id] = BlockReason(.changedSinceScan)
            }
        }
        return (problems, report.config)
    }

    /// 动手前一刻的快速复查：重新读取进程和启动入口，再让规则重新选一遍，不遍历内容。返回不能动手的原因。
    /// 整棵核对要花时间，这期间可能有人启动了程序、切换了版本，或者开始更新
    func lastMomentProblem(with item: ScanItem) throws -> BlockReason? {
        guard let rule = RuleCatalog.all.first(where: { $0.id == item.ruleID }) else { return BlockReason(.changedSinceScan) }
        let pass = Pass(environment: environment)
        return try pass.useProblem(rule, item.paths) ?? pass.selectionProblem(rule, item)
    }
}

/// 一次扫描共用的状态：同一份进程列表、启动入口和配置
private struct Pass {
    let home: HomeDirectory
    let now: Date
    let config: RuleConfig
    let configProblem: RuleConfig.Invalid?
    let snapshot: ProcessSnapshot
    let launchers: LauncherIndex
    let inspector: TreeInspector
    private let processes: [ProcessFootprint]
    private let gradleProjects: Lazy<GradleProjects>

    init(environment: CleanScanner.Environment) {
        home = environment.home
        now = environment.now()
        switch environment.config() {
        case .success(let value): (config, configProblem) = (value, nil)
        case .failure(let problem): (config, configProblem) = (.standard, problem)
        }
        snapshot = environment.processes.snapshot()
        launchers = LauncherIndex(directories: environment.launcherDirectories, home: home)
        inspector = TreeInspector(home: home, policy: PathPolicy(userKept: config.keepPaths), userID: environment.userID)
        processes = snapshot.processes.map(ProcessFootprint.init)
        gradleProjects = Lazy { [home] in try GradleProjects(home: home) }
    }

    func scan(_ rule: CleanRule, only: Set<ScanItem.ID>?) throws -> RuleResult {
        func result(_ access: RuleResult.Access, _ reasons: [BlockReason] = [], _ items: [ScanItem] = []) -> RuleResult {
            RuleResult(rule: rule, access: access, reasons: reasons, items: items)
        }
        if config.disabledRules.contains(rule.id) { return result(.disabled) }
        // 可执行规则的根目录不能与禁区或保留名单重叠
        if rule.tier != .viewOnly, let denial = PathPolicy().denial(for: rule.root) { return result(.blocked, [denial]) }

        let root: DirectoryHandle
        do {
            root = try home.handle.openDescendant(rule.root.components)
        } catch FileSystemError.notFound {
            return result(.notFound)
        } catch FileSystemError.permissionDenied {
            return result(.permissionDenied)
        } catch let error as FileSystemError {
            return result(.blocked, [BlockReason(error)])
        }

        let selection: Selection
        do {
            selection = try select(rule, root)
        } catch FileSystemError.notFound {
            // 根目录还在，是里面的东西在列出之后消失了
            return result(.blocked, [BlockReason(.changedSinceScan)])
        } catch let error as FileSystemError {
            return result(.blocked, [BlockReason(error)])
        }

        let reasons = rule.tier == .viewOnly ? [] : selection.ruleReasons + ruleProblems(rule)
        let items = try selection.candidates.filter { only?.contains(ScanItem.id(rule: rule.id, name: $0.name)) != false }.map {
            try Task.checkCancellation()
            return try evaluate($0, rule: rule, ruleReasons: reasons, idleSince: idleSince(rule))
        }
        return result(.readable, reasons, items)
    }

    private func idleSince(_ rule: CleanRule) -> Date {
        now.addingTimeInterval(-Double(config.minIdleHours[rule.id] ?? rule.minIdleHours) * 3600)
    }

    private func select(_ rule: CleanRule, _ root: DirectoryHandle, inProgress: ScanItem? = nil) throws -> Selection {
        try CandidateSelector(
            rule: rule,
            root: root,
            home: home,
            launchers: launchers,
            gradleProjects: gradleProjects.value,
            keepLatest: config.keepLatest[rule.id] ?? rule.keepLatest,
            idleSince: idleSince(rule),
            inProgress: inProgress
        ).select()
    }

    /// 规则现在还会不会选它，列不出来就是有变化。
    /// 重新选择要花时间，会让刚读的进程列表过时，所以只用在结果会受其他条目影响的规则上：
    /// 只按名称认的，是不是同一个东西另有核对；Gradle 要扫描整个 `~/Work`，隔得太开。
    func selectionProblem(_ rule: CleanRule, _ item: ScanItem) throws -> BlockReason? {
        switch rule.selector {
        case .children, .nested, .launcherFiles, .gradleUnused, .gradleInUse: return nil
        case .byRecency, .claudeVersions, .cursorVersions, .grokVersions: break
        }
        let selection = try select(rule, home.handle.openDescendant(rule.root.components), inProgress: item)
        if let reason = selection.ruleReasons.first { return reason }
        return switch selection.candidates.first(where: { $0.name == item.name })?.verdict {
        case .candidate: nil
        case .kept(let reason), .blocked(let reason): reason
        case nil: BlockReason(.changedSinceScan)
        }
    }

    private func ruleProblems(_ rule: CleanRule) -> [BlockReason] {
        var reasons: [BlockReason] = []
        if configProblem != nil { reasons.append(BlockReason(.configInvalid)) }
        if !snapshot.isComplete { reasons.append(BlockReason(.usageUnknown)) }
        // 漏掉的入口可能指向任何一个候选项，所以每条规则都要拦
        if let problem = launchers.problem { reasons.append(BlockReason(.launchersUnreadable, problem)) }
        let users = snapshot.processes.flatMap { process in rule.tools.filter { $0.matches(process, now: now) }.map { (process, $0.startupEnds(process)) } }
        if let (process, startupEnds) = users.first {
            // 有一个说不准什么时候用完，就不写时间
            let ends = users.compactMap(\.1)
            let name = startupEnds == nil ? process.name : "npm 刚启动的服务"
            reasons.append(BlockReason(.inUse, "\(name)（进程 \(process.id)）", clearsAt: ends.count == users.count ? ends.max() : nil))
        }
        if let app = rule.apps.first(where: { app in snapshot.processes.contains { $0.belongs(toApp: app) } }) {
            reasons.append(BlockReason(.appRunning, app))
        }
        return reasons
    }

    private func evaluate(_ candidate: Candidate, rule: CleanRule, ruleReasons: [BlockReason], idleSince: Date) throws -> ScanItem {
        let paths = try candidate.targets.map { try RelativePath(rule.root.components + $0.components) }
        func item(_ state: ItemState, _ reasons: [BlockReason], _ manifests: [TreeManifest] = []) -> ScanItem {
            ScanItem(ruleID: rule.id, name: candidate.name, paths: paths, state: state, reasons: reasons, manifests: manifests)
        }

        var reasons: [BlockReason] = []
        switch candidate.verdict {
        case .kept(let reason): return item(.kept, [reason])
        case .blocked(let reason): reasons.append(reason)
        case .candidate:
            // 不管哪条规则，启动入口指向的东西都不能动
            if rule.tier != .viewOnly, paths.contains(where: launchers.refers(to:)) { return item(.kept, [BlockReason(.usedByLauncher)]) }
        }

        var manifests: [TreeManifest] = []
        var links = TreeInspector.HardLinks()
        for (path, target) in zip(paths, candidate.targets) {
            do {
                manifests.append(try inspector.inspect(path, expecting: target.kind, links: &links))
            } catch let rejection as TreeInspector.Rejection {
                let isKept = [.keptApp, .userKept].contains(rejection.reason.code)
                return item(isKept ? .kept : .blocked, reasons + [rejection.reason])
            }
        }
        // 只看大小的规则只关心数字全不全
        if rule.tier == .viewOnly {
            return item(manifests.isEmpty ? .blocked : .reportOnly, reasons + manifests.filter { !$0.isComplete }.flatMap(\.issues), manifests)
        }
        reasons += manifests.flatMap(\.issues)

        if let process = paths.lazy.compactMap(processRunning(inside:)).first {
            reasons.append(BlockReason(.inUse, "\(process.name)（进程 \(process.id)）"))
        }
        if let latest = manifests.map(\.latestChange).max(), latest.date > idleSince {
            reasons.append(BlockReason(.changedRecently, clearsAt: latest.date + now.timeIntervalSince(idleSince)))
        }
        reasons += ruleReasons
        return item(reasons.isEmpty && !manifests.isEmpty ? .ready : .blocked, reasons, manifests)
    }

    private func processRunning(inside path: RelativePath) -> RunningProcess? {
        processes.first { $0.touches(path, home: home) }?.process
    }

    /// 有没有谁在用。一组里的几个位置一起看：前一个移走之后，入口断在它那里，也算还在用这一组
    func useProblem(_ rule: CleanRule, _ paths: [RelativePath]) -> BlockReason? {
        if let problem = ruleProblems(rule).first { return problem }
        if paths.contains(where: launchers.refers(to:)) { return BlockReason(.usedByLauncher) }
        return paths.lazy.compactMap(processRunning).first.map { BlockReason(.inUse, "\($0.name)（进程 \($0.id)）") }
    }
}

/// 只在用到时计算一次。一次扫描在同一个任务里顺序执行，不跨线程共享。
private final class Lazy<Value> {
    private let compute: () throws -> Value
    private var cached: Value?

    init(_ compute: @escaping () throws -> Value) { self.compute = compute }

    func value() throws -> Value {
        if let cached { return cached }
        let value = try compute()
        cached = value
        return value
    }
}
