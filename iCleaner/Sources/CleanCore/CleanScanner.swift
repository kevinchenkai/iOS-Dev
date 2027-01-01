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
        guard CloudFiles.disableAutomaticDownload() else { throw ScanError.cloudProtectionUnavailable }
        let clock = ContinuousClock()
        let start = clock.now
        let pass = Pass(environment: environment)

        var results: [RuleResult] = []
        for (index, rule) in rules.enumerated() {
            try Task.checkCancellation()
            onProgress?(index, rule)
            results.append(try pass.scan(rule))
        }
        try Task.checkCancellation()
        return ScanReport(
            startedAt: pass.now, duration: clock.now - start,
            configProblem: pass.configProblem, results: results
        )
    }

    /// 执行前复核：重新扫描涉及的规则（进程、启动入口、配置都重新读取），与确认时的清单逐项比对。
    /// 返回不能继续的项和原因；没有出现在结果里的项表示没有变化。
    ///
    /// 通过复核不等于可以按路径直接动手：返回之后路径仍可能被替换。执行入口必须逐组复核，
    /// 并自己从主目录逐级打开，核对 `ancestors` 和每个条目仍与清单一致（见方案 4.1）。
    @concurrent
    public func recheck(_ approved: [ScanItem]) async throws -> [ScanItem.ID: BlockReason] {
        let ruleIDs = Set(approved.map(\.ruleID))
        let report = try await scan(rules: RuleCatalog.all.filter { ruleIDs.contains($0.id) })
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
        return problems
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
    /// 每个进程牵涉到的位置，已统一写法，避免每个候选项重复计算
    private let processes: [(places: [String], arguments: [String], process: RunningProcess)]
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
        processes = snapshot.processes.map { (Self.places($0), $0.arguments.map(normalizedName), $0) }
        gradleProjects = Lazy { [home] in try GradleProjects(home: home) }
    }

    func scan(_ rule: CleanRule) throws -> RuleResult {
        func result(_ access: RuleResult.Access, _ reasons: [BlockReason] = [], _ items: [ScanItem] = []) -> RuleResult {
            RuleResult(rule: rule, access: access, reasons: reasons, items: items)
        }
        if config.disabledRules.contains(rule.id) { return result(.disabled) }
        // 可执行规则的根目录不能与禁区或保留名单重叠
        if rule.tier != .viewOnly, let denial = PathPolicy().denial(for: rule.root) { return result(.blocked, [denial]) }

        let idleHours = config.minIdleHours[rule.id] ?? rule.minIdleHours
        let idleSince = now.addingTimeInterval(-Double(idleHours) * 3600)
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
            selection = try CandidateSelector(
                rule: rule,
                root: root,
                home: home,
                launchers: launchers,
                gradleProjects: gradleProjects.value,
                keepLatest: config.keepLatest[rule.id] ?? rule.keepLatest,
                idleSince: idleSince
            ).select()
        } catch FileSystemError.notFound {
            // 根目录还在，是里面的东西在列出之后消失了
            return result(.blocked, [BlockReason(.changedSinceScan)])
        } catch let error as FileSystemError {
            return result(.blocked, [BlockReason(error)])
        }

        let reasons = rule.tier == .viewOnly ? [] : selection.ruleReasons + ruleProblems(rule)
        let items = try selection.candidates.map {
            try Task.checkCancellation()
            return try evaluate($0, rule: rule, ruleReasons: reasons, idleSince: idleSince)
        }
        return result(.readable, reasons, items)
    }

    private func ruleProblems(_ rule: CleanRule) -> [BlockReason] {
        var reasons: [BlockReason] = []
        if configProblem != nil { reasons.append(BlockReason(.configInvalid)) }
        if !snapshot.isComplete { reasons.append(BlockReason(.usageUnknown)) }
        if let process = snapshot.processes.first(where: { process in rule.tools.contains { $0.matches(process, now: now) } }) {
            reasons.append(BlockReason(.inUse, "\(process.name)（进程 \(process.id)）"))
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
            if rule.tier != .viewOnly, paths.contains(where: launchers.refers(to:)) { return item(.kept, [BlockReason(.currentVersion)]) }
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
            reasons.append(BlockReason(.changedRecently))
        }
        reasons += ruleReasons
        return item(reasons.isEmpty && !manifests.isEmpty ? .ready : .blocked, reasons, manifests)
    }

    /// 可执行文件、当前目录在处理对象里面，或者启动参数提到了里面的文件（例如 `node <版本目录>/index.js`）
    private func processRunning(inside path: RelativePath) -> RunningProcess? {
        let target = normalizedName(home.path + "/" + path.description)
        return processes.first { entry in
            entry.places.contains { $0 == target || $0.hasPrefix(target + "/") }
                || entry.arguments.contains { $0 == target || $0.contains(target + "/") }
        }?.process
    }

    /// 参数可能是相对路径，也可能写成 `--选项=路径` 或用冒号隔开的一串，都还原成完整路径
    private static func places(_ process: RunningProcess) -> [String] {
        let fromArguments = process.arguments.flatMap { argument in
            argument.split(whereSeparator: { "=:".contains($0) }).map { piece in
                "/" + LauncherIndex.lexicalComponents(String(piece), from: process.workingDirectory).joined(separator: "/")
            }
        }
        return ([process.path, process.workingDirectory] + fromArguments).map(normalizedName)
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
