import Foundation

/// 规则选出的候选项，尚未校验路径和遍历内容
struct Candidate {
    enum Verdict {
        case candidate
        case kept(BlockReason)
        case blocked(BlockReason)
    }

    struct Target {
        /// 相对规则根目录
        let components: [String]
        let kind: FileNode.Kind
    }

    let name: String
    let targets: [Target]
    var verdict: Verdict = .candidate

    static func blocked(_ name: String, _ code: BlockReason.Code, _ detail: String? = nil) -> Candidate {
        Candidate(name: name, targets: [], verdict: .blocked(BlockReason(code, detail)))
    }
}

struct Selection {
    var candidates: [Candidate] = []
    /// 影响整条规则的问题，例如无法确认当前版本
    var ruleReasons: [BlockReason] = []
}

/// 参与“保留哪些版本”判断的一个版本
private struct InstalledVersion {
    let name: String
    let version: ToolVersion
    let targets: [Candidate.Target]
    /// 处理对象各自的身份
    let ids: Set<FileID>
    /// 它的启动文件。没有就是断链或没装完，不能算数，否则会挤占保留名额。
    let program: FileID?

    var isComplete: Bool { program != nil }
}

/// 列出根目录下的候选项，并判断哪些版本要保留。只读。
struct CandidateSelector {
    let rule: CleanRule
    let root: DirectoryHandle
    let home: HomeDirectory
    let launchers: LauncherIndex
    let gradleProjects: () throws -> GradleProjects
    let keepLatest: Int
    let idleSince: Date

    func select() throws -> Selection {
        switch rule.selector {
        case .children(let kinds, let listsOthers, let matching): try children(kinds: kinds, listsOthers: listsOthers, matching: matching)
        case .nested(let parent, let matching): try nested(parent: parent, matching: matching)
        case .byRecency(let matching): try byRecency(matching: matching)
        case .launcherFiles(let matching): try launcherFiles(matching: matching)
        case .claudeVersions: try claudeVersions()
        case .cursorVersions: try cursorVersions()
        case .grokVersions: try grokVersions()
        case .gradleUnused: try gradle(inUse: false)
        case .gradleInUse: try gradle(inUse: true)
        }
    }

    private func entries(_ directory: DirectoryHandle) throws -> [String] {
        try Task.checkCancellation()
        return try directory.entryNames().filter { $0 != ".DS_Store" }
    }

    // MARK: - 按名称

    private func children(kinds: Set<FileNode.Kind>, listsOthers: Bool, matching: CleanRule.NameFilter) throws -> Selection {
        var selection = Selection()
        for name in try entries(root) {
            guard matching(name) else {
                if listsOthers, !name.hasPrefix(".") { selection.candidates.append(.blocked(name, .unrecognizedName)) }
                continue
            }
            let kind = try root.metadata(name).kind
            selection.candidates.append(
                kinds.contains(kind)
                    ? Candidate(name: name, targets: [.init(components: [name], kind: kind)])
                    : .blocked(name, .unexpectedKind)
            )
        }
        return selection
    }

    /// 和启动入口放在一起的旧程序。不能启动的说不清是什么，跳过；被入口指向的由扫描器统一保留。
    private func launcherFiles(matching: CleanRule.NameFilter) throws -> Selection {
        var selection = try children(kinds: [.file], listsOthers: false, matching: matching)
        for index in selection.candidates.indices where try root.program(selection.candidates[index].name) == nil {
            selection.candidates[index].verdict = .blocked(BlockReason(.unrecognizedName))
        }
        return selection
    }

    private func nested(parent: CleanRule.NameFilter, matching: CleanRule.NameFilter) throws -> Selection {
        var selection = Selection()
        for parentName in try entries(root) where parent(parentName) {
            guard try root.metadata(parentName).kind == .directory else { continue }
            do {
                let directory = try root.openChild(parentName)
                for name in try entries(directory) where matching(name) {
                    let label = parentName + "/" + name
                    let kind = try directory.metadata(name).kind
                    selection.candidates.append(
                        kind == .directory
                            ? Candidate(name: label, targets: [.init(components: [parentName, name], kind: kind)])
                            : .blocked(label, .unexpectedKind)
                    )
                }
            } catch is FileSystemError {
                // 一个账号读不了，不影响其他账号
                selection.candidates.append(.blocked(parentName, .unreadable))
            }
        }
        return selection
    }

    private func byRecency(matching: CleanRule.NameFilter) throws -> Selection {
        var selection = Selection()
        var found: [(name: String, changed: Timestamp)] = []
        for name in try entries(root) {
            let node = try root.metadata(name)
            if matching(name), node.kind == .directory {
                found.append((name, node.latestChange))
            } else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
            }
        }
        found.sort { $0.changed > $1.changed }
        let oldestKept = Self.oldestKept(found.map(\.changed), keeping: keepLatest)
        for entry in found {
            var candidate = Candidate(name: entry.name, targets: [.init(components: [entry.name], kind: .directory)])
            if let oldestKept, entry.changed >= oldestKept { candidate.verdict = .kept(BlockReason(.latestVersion)) }
            selection.candidates.append(candidate)
        }
        return selection
    }

    /// 不早于这个时间的都保留。时间相同的分不出先后，一起保留，所以可能比 `count` 多。
    static func oldestKept(_ changes: [Timestamp], keeping count: Int) -> Timestamp? {
        changes.sorted { $0 > $1 }.prefix(count).last
    }

    // MARK: - 按版本

    /// 保留当前的、最新的、不比当前旧的，其余为候选。
    /// 有多个入口时以最旧的那个为准：比它新的都可能是某个入口准备切换过去的版本。
    private func retain(_ versions: [InstalledVersion], users: LinkUsers, into selection: inout Selection) {
        if let problem = users.problem { selection.ruleReasons.append(BlockReason(.linksUnreadable, problem)) }
        // 入口最终启动的就是这个版本的启动文件才算当前版本，只是路过它的目录不算
        func isCurrent(_ version: InstalledVersion) -> Bool { version.program.map(launchers.programs.contains) ?? false }
        let current = versions.filter(isCurrent)
        guard !launchers.hasBroken(inside: rule.root), !current.isEmpty else {
            selection.ruleReasons.append(BlockReason(.currentVersionUnknown))
            selection.candidates += versions.map {
                Candidate(name: $0.name, targets: $0.targets, verdict: $0.isComplete ? .candidate : .blocked(BlockReason(.incompleteInstall)))
            }
            return
        }
        func isOlder(_ a: ToolVersion, than b: ToolVersion) -> Bool { a.compare(b) == .orderedAscending }
        let oldestCurrent = current.map(\.version).min(by: isOlder)!
        let ranked = versions.filter(\.isComplete).map(\.version).sorted { isOlder($1, than: $0) }
        let oldestKept = ranked.prefix(keepLatest).last

        for version in versions {
            let order = version.version.compare(oldestCurrent)
            let verdict: Candidate.Verdict = if isCurrent(version) {
                .kept(BlockReason(.currentVersion))
            } else if !version.isComplete {
                .blocked(BlockReason(.incompleteInstall))
            } else if order == .orderedDescending {
                .kept(BlockReason(.newerThanCurrent))
            } else if order == .orderedSame {
                .kept(BlockReason(.sameDateAsCurrent))
            } else if let oldestKept, !isOlder(version.version, than: oldestKept) {
                .kept(BlockReason(.latestVersion))
            } else if users.hasOthers(using: version.ids) {
                .blocked(BlockReason(.sharedBundle))
            } else {
                .candidate
            }
            selection.candidates.append(Candidate(name: version.name, targets: version.targets, verdict: verdict))
        }
    }

    /// 布局：`versions/<版本>` 链接到 `versions/bundles/<版本>@<哈希>/claude.app/…`；更早的版本直接是一个可执行文件
    private func claudeVersions() throws -> Selection {
        var selection = Selection()
        var versions: [InstalledVersion] = []
        let bundles = try bundlesDirectory()
        let users = try linkUsers(bundles: bundles)

        for name in try entries(root) {
            let node = try root.metadata(name)
            if node.id == bundles?.node.id { continue }
            guard let version = ToolVersion.semantic(name) else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
                continue
            }
            let target = node.kind == .symlink ? try? RelativePath(root.readLink(name)) : nil
            if node.kind == .file {
                versions.append(InstalledVersion(
                    name: name, version: version, targets: [.init(components: [name], kind: .file)],
                    ids: [node.id], program: try root.program(name)
                ))
            } else if let target, let bundle = Self.bundleName(linkTarget: target, version: name) {
                let bundleID = try? bundles?.metadata(bundle).id
                versions.append(InstalledVersion(
                    name: name, version: version,
                    targets: [.init(components: [name], kind: .symlink), .init(components: ["bundles", bundle], kind: .directory)],
                    // 确认不了实体是谁，就按安装不完整跳过
                    ids: Set([node.id, bundleID].compactMap(\.self)), program: bundleID == nil ? nil : program(at: target.components).id
                ))
            } else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
            }
        }
        retain(versions, users: users, into: &selection)

        if let bundles {
            for name in try entries(bundles) where try !users.isUsedByVersion(bundles.metadata(name).id) {
                selection.candidates.append(.blocked("bundles/" + name, .unlinkedBundle))
            }
        }
        return selection
    }

    /// 直接按标准名打开，由系统决定是哪个目录，不从列表里挑看着像的
    private func bundlesDirectory() throws -> DirectoryHandle? {
        do {
            return try root.metadata("bundles").kind == .directory ? root.openChild("bundles") : nil
        } catch FileSystemError.notFound {
            return nil
        }
    }

    /// 版本目录里每个条目被哪些其他条目里的链接用到。
    /// 条目按身份区分：名称看着一样的两个目录不能当成一个，否则别人的引用会被误认成自引用。
    private struct LinkUsers {
        fileprivate var users: [FileID: Set<FileID>] = [:]
        fileprivate var bundles: Set<FileID> = []
        /// 第一个说不清的位置。不为 nil 时不能断定哪些版本没人用。
        var problem: String?

        /// 除了这一组自己，还有没有别的条目在用
        func hasOthers(using group: Set<FileID>) -> Bool {
            group.contains { !users[$0, default: []].isSubset(of: group) }
        }

        func isUsedByVersion(_ bundle: FileID) -> Bool { !users[bundle, default: []].isSubset(of: bundles) }
    }

    /// 查遍整个版本目录里的链接，包括要保留的版本内部。看不懂的、绕了几层的、断开的都算，它们同样依赖实体。
    /// 条目是版本目录的直属子项；`bundles` 里的各算一个。
    private func linkUsers(bundles: DirectoryHandle? = nil) throws -> LinkUsers {
        var result = LinkUsers()
        var links: [(path: [String], source: FileID)] = []
        var items: Set<FileID> = []

        func visit(_ directory: DirectoryHandle, _ components: [String], source: FileID?) throws {
            try Task.checkCancellation()
            for (name, listed) in try directory.entries() {
                let path = components + [name]
                do {
                    let kind = try listed ?? directory.metadata(name).kind
                    let isContainer = try source == nil && components.isEmpty && bundles != nil && directory.metadata(name).id == bundles?.node.id
                    // 第一层的身份就是条目的身份，再往下都属于它
                    let item = try source ?? directory.metadata(name).id
                    if source == nil, !isContainer {
                        items.insert(item)
                        if !components.isEmpty { result.bundles.insert(item) }
                    }
                    switch kind {
                    case .directory:
                        guard path.count < 100, !PathPolicy.isOffLimits(rule.root.components + path, name: name) else {
                            result.problem = result.problem ?? path.joined(separator: "/")
                            continue
                        }
                        try visit(directory.openChild(name), path, source: isContainer ? nil : item)
                    case .symlink: links.append((path, item))
                    case .file, .other: break
                    }
                } catch is FileSystemError {
                    result.problem = result.problem ?? path.joined(separator: "/")
                }
            }
        }
        try visit(root, [], source: nil)

        for link in links {
            let trace = LinkTrace(path: root.path + "/" + link.path.joined(separator: "/"), home: home)
            if trace.end == .unknown { result.problem = result.problem ?? link.path.joined(separator: "/") }
            for case let used? in trace.places.map(\.id) where used != link.source && items.contains(used) {
                result.users[used, default: []].insert(link.source)
            }
        }
        return result
    }

    /// 只认 `bundles/<同一版本>@…/…` 这种相对链接，其余写法都当作看不懂
    static func bundleName(linkTarget: RelativePath, version: String) -> String? {
        let parts = linkTarget.components
        guard parts.count > 2, parts[0] == "bundles", parts[1].hasPrefix(version + "@") else { return nil }
        return parts[1]
    }

    /// 布局：`versions/<日期>-<哈希>/cursor-agent`。更新时先下载到以 `.` 开头的同名目录，完成后才改名
    private func cursorVersions() throws -> Selection {
        var selection = Selection()
        var versions: [InstalledVersion] = []
        let users = try linkUsers()

        for name in try entries(root) {
            let isStaged = name.hasPrefix(".")
            let node = try root.metadata(name)
            guard node.kind == .directory, let version = ToolVersion.dated(isStaged ? String(name.dropFirst()) : name) else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
                continue
            }
            let targets = [Candidate.Target(components: [name], kind: .directory)]
            let program = program(at: [name, "cursor-agent"])
            if isStaged, program.id.map(launchers.programs.contains) != true {
                // 明确没有启动文件，才是没下载完的残留；有但不正常的不能当作没有
                switch program {
                case .missing where users.hasOthers(using: [node.id]): selection.candidates.append(.blocked(name, .sharedBundle))
                case .missing: selection.candidates.append(Candidate(name: name, targets: targets))
                case .valid: selection.candidates.append(.blocked(name, .unrecognizedName))
                case .invalid: selection.candidates.append(.blocked(name, .incompleteInstall))
                }
            } else {
                versions.append(InstalledVersion(name: name, version: version, targets: targets, ids: [node.id], program: program.id))
            }
        }
        retain(versions, users: users, into: &selection)
        if try isCursorUpdating() { selection.ruleReasons.append(BlockReason(.updateInProgress)) }
        return selection
    }

    private func isCursorUpdating() throws -> Bool {
        do {
            let parent = try home.handle.openDescendant(rule.root.components.dropLast())
            return try parent.metadata(".install.lock").latestChange.date > idleSince
        } catch FileSystemError.notFound {
            return false
        }
    }

    /// 布局：`downloads/grok-<版本>-macos-aarch64`，`~/.grok/bin` 里的链接指向当前版本
    private func grokVersions() throws -> Selection {
        var selection = Selection()
        var versions: [InstalledVersion] = []
        for name in try entries(root) {
            let node = try root.metadata(name)
            let prefix = "grok-", suffix = "-macos-aarch64"
            guard node.kind == .file, name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count,
                  let version = ToolVersion.semantic(String(name.dropFirst(prefix.count).dropLast(suffix.count))) else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
                continue
            }
            versions.append(InstalledVersion(
                name: name, version: version, targets: [.init(components: [name], kind: .file)],
                ids: [node.id], program: try root.program(name)
            ))
        }
        retain(versions, users: try linkUsers(), into: &selection)
        return selection
    }

    private enum ProgramState {
        case missing, valid(FileID)
        /// 有这个名字，但不是能启动的程序，或者读不出来
        case invalid

        var id: FileID? { if case .valid(let id) = self { id } else { nil } }
    }

    private func program(at components: [String]) -> ProgramState {
        // 从链接目标里拆出来的路径也可能写着禁区
        for count in 1...components.count where PathPolicy.isOffLimits(rule.root.components + components.prefix(count), name: components[count - 1]) { return .invalid }
        do {
            return try root.openDescendant(components.dropLast()).program(components.last!).map(ProgramState.valid) ?? .invalid
        } catch FileSystemError.notFound {
            return .missing
        } catch {
            return .invalid
        }
    }

    // MARK: - Gradle

    /// 一个版本的缓存、发行包和守护进程日志算作一组；公共缓存单独列
    private func gradle(inUse: Bool) throws -> Selection {
        var selection = Selection()
        var targets: [String: [Candidate.Target]] = [:]
        func collect(_ path: [String], version: (String) -> String?) throws {
            let directory: DirectoryHandle
            do { directory = try root.openDescendant(path) } catch FileSystemError.notFound { return }
            for name in try entries(directory) {
                guard let version = version(name), ToolVersion.gradle(version) != nil,
                      try directory.metadata(name).kind == .directory else { continue }
                targets[version, default: []].append(.init(components: path + [name], kind: .directory))
            }
        }
        try collect(["caches"]) { $0 }
        try collect(["wrapper", "dists"]) { name in
            GradleProjects.distribution(name).flatMap { ["bin", "all"].contains($0.kind) ? $0.version : nil }
        }
        try collect(["daemon"]) { $0 }

        let projects = try gradleProjects()
        let used = projects.versions
        func isUsed(_ name: String) -> Bool { used.contains { $0.compare(ToolVersion.gradle(name)!) == .orderedSame } }
        let names = targets.keys.sorted { ToolVersion.gradle($0)!.compare(ToolVersion.gradle($1)!) == .orderedAscending }

        // 有项目看不懂，就说不清哪些版本在用；一个项目都没找到，也不能断定旧版本没人用
        if !projects.isComplete || used.isEmpty { selection.ruleReasons.append(BlockReason(.currentVersionUnknown)) }

        if inUse {
            for name in names where isUsed(name) { selection.candidates.append(Candidate(name: name, targets: targets[name]!)) }
            for shared in ["modules-2", "build-cache-1"] {
                do {
                    let kind = try root.openChild("caches").metadata(shared).kind
                    selection.candidates.append(
                        kind == .directory
                            ? Candidate(name: shared, targets: [.init(components: ["caches", shared], kind: kind)])
                            : .blocked(shared, .unexpectedKind)
                    )
                } catch FileSystemError.notFound {
                    continue
                } catch is FileSystemError {
                    selection.candidates.append(.blocked(shared, .unreadable))
                }
            }
            return selection
        }

        for name in names {
            var candidate = Candidate(name: name, targets: targets[name]!)
            if isUsed(name) {
                candidate.verdict = .kept(BlockReason(.usedByProject))
            } else if !used.isEmpty, used.allSatisfy({ $0.compare(ToolVersion.gradle(name)!) == .orderedAscending }) {
                candidate.verdict = .kept(BlockReason(.newerThanCurrent))
            }
            selection.candidates.append(candidate)
        }
        return selection
    }
}
