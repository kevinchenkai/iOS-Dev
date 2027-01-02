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
    /// 处理对象在 `LinkUsers` 里对应的条目
    let items: Set<String>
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
    /// 正在处理的那一项。一组里前面的可能已经移走，剩下的仍按原来的版本判断
    var inProgress: ScanItem?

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
                if listsOthers, !isHidden(name) { selection.candidates.append(.blocked(name, .unrecognizedName)) }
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
            guard matching(name), case let node = try root.metadata(name), node.kind == .directory else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
                continue
            }
            found.append((name, node.latestChange))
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
        func isCurrent(_ version: InstalledVersion) -> Bool { version.program.map(launchers.launches) ?? false }
        let current = versions.filter(isCurrent)
        // 有入口启动的是认不出版本的程序（例如自己留的回退版本），就不知道该从哪个版本开始保留
        let known = Set(versions.compactMap(\.program))
        guard !launchers.hasBroken(inside: rule.root), !current.isEmpty, launchers.programs(inside: rule.root).allSatisfy(known.contains) else {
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
            } else if users.hasOthers(using: version.items) {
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

        let names = try entries(root)
        for name in names {
            if let bundles, normalizedName(name) == "bundles", try root.metadata(name).id == bundles.node.id { continue }
            guard let version = ToolVersion.semantic(name) else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
                continue
            }
            let node = try root.metadata(name)
            let target = node.kind == .symlink ? try? RelativePath(root.readLink(name)) : nil
            if node.kind == .file {
                versions.append(InstalledVersion(
                    name: name, version: version, targets: [.init(components: [name], kind: .file)],
                    items: [name], program: try root.program(name)
                ))
            } else if let target, let bundle = Self.bundleName(linkTarget: target, version: name) {
                let bundleID = try? bundles?.metadata(bundle).id
                versions.append(InstalledVersion(
                    name: name, version: version,
                    targets: [.init(components: [name], kind: .symlink), .init(components: ["bundles", bundle], kind: .directory)],
                    // 确认不了实体是谁，就按安装不完整跳过
                    items: (bundleID.map(users.items) ?? []).union([name]), program: bundleID == nil ? nil : program(at: target.components).id
                ))
            } else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
            }
        }
        // 版本链接已经移走，只剩实体：版本和名额照旧，再看有没有别人在用它
        if let item = inProgress, item.paths.count == 2, !names.contains(item.name), let version = ToolVersion.semantic(item.name),
           let bundle = try? bundles?.metadata(item.paths[1].components.last!).id {
            versions.append(InstalledVersion(name: item.name, version: version, targets: [], items: users.items(bundle).union([item.name]), program: bundle))
        }
        retain(versions, users: users, into: &selection)

        if let bundles {
            for name in try entries(bundles) where !users.isUsedByVersion(bundle: name) {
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
    /// 条目是版本目录的直属子项，用磁盘上的原始名称表示；`bundles` 里的各算一个，写成 `bundles/<名称>`。
    /// 链接用到了谁按文件 ID 判断：名称看着一样的可能是两个目录，同一个文件也可能有两个名称。
    private struct LinkUsers {
        fileprivate var users: [String: Set<String>] = [:]
        fileprivate var itemsByID: [FileID: Set<String>] = [:]
        /// 第一个说不清的位置。不为 nil 时不能断定哪些版本没人用。
        var problem: String?

        func items(_ id: FileID) -> Set<String> { itemsByID[id, default: []] }

        /// 除了这一组自己，还有没有别的条目在用
        func hasOthers(using group: Set<String>) -> Bool {
            group.contains { !users[$0, default: []].isSubset(of: group) }
        }

        func isUsedByVersion(bundle: String) -> Bool { users["bundles/" + bundle, default: []].contains { !$0.utf8.starts(with: "bundles/".utf8) } }
    }

    /// 查遍整个版本目录里的链接，包括要保留的版本内部。看不懂的、绕了几层的、断开的都算，它们同样依赖实体。
    private func linkUsers(bundles: DirectoryHandle? = nil) throws -> LinkUsers {
        var result = LinkUsers()
        var links: [(path: [String], source: String)] = []

        func visit(_ directory: DirectoryHandle, _ components: [String], source: String?) throws {
            try Task.checkCancellation()
            for (name, listed) in try directory.entries() {
                let path = components + [name], label = path.joined(separator: "/")
                // `.git` 里可能有链接，但不能进去看
                guard path.count < 100, !PathPolicy.isForbiddenName(name) else {
                    result.problem = result.problem ?? label
                    continue
                }
                do {
                    var item = source
                    if source == nil {
                        let id = try directory.metadata(name).id
                        if !components.isEmpty || id != bundles?.node.id {
                            // `bundles` 在磁盘上可能是别的大小写，这里统一写法
                            let own = components.isEmpty ? name : "bundles/" + name
                            result.itemsByID[id, default: []].insert(own)
                            item = own
                        }
                    }
                    switch try listed ?? directory.metadata(name).kind {
                    case .directory: try visit(directory.openChild(name), path, source: item)
                    case .symlink: links.append((path, item ?? name))
                    case .file, .other: break
                    }
                } catch is FileSystemError {
                    result.problem = result.problem ?? label
                }
            }
        }
        try visit(root, [], source: nil)

        for link in links {
            let trace = LinkTrace(path: root.path + "/" + link.path.joined(separator: "/"), home: home)
            if trace.end == .unknown { result.problem = result.problem ?? link.path.joined(separator: "/") }
            for id in trace.places.compactMap(\.id) {
                for used in result.items(id) where used != link.source { result.users[used, default: []].insert(link.source) }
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
            let staged = middle(of: name, prefix: ".")
            guard let version = ToolVersion.dated(staged ?? name), try root.metadata(name).kind == .directory else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
                continue
            }
            let targets = [Candidate.Target(components: [name], kind: .directory)]
            let program = program(at: [name, "cursor-agent"])
            if staged != nil, program.id.map(launchers.launches) != true {
                // 明确没有启动文件，才是没下载完的残留；有但不正常的不能当作没有
                switch program {
                case .missing where users.hasOthers(using: [name]): selection.candidates.append(.blocked(name, .sharedBundle))
                case .missing: selection.candidates.append(Candidate(name: name, targets: targets))
                case .valid: selection.candidates.append(.blocked(name, .unrecognizedName))
                case .invalid: selection.candidates.append(.blocked(name, .incompleteInstall))
                }
            } else {
                versions.append(InstalledVersion(name: name, version: version, targets: targets, items: [name], program: program.id))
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
            guard let version = ToolVersion.grok(name),
                  try root.metadata(name).kind == .file else {
                selection.candidates.append(.blocked(name, .unrecognizedName))
                continue
            }
            versions.append(InstalledVersion(
                name: name, version: version, targets: [.init(components: [name], kind: .file)],
                items: [name], program: try root.program(name)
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
        try collect(["wrapper", "dists"], version: Self.gradleVersion(distribution:))
        try collect(["daemon"]) { $0 }

        let projects = try gradleProjects()
        let used = projects.versions
        func isUsed(_ name: String) -> Bool { used.contains { $0.compare(ToolVersion.gradle(name)!) == .orderedSame } }
        let names = targets.keys.sorted { ToolVersion.gradle($0)!.compare(ToolVersion.gradle($1)!) == .orderedAscending }

        // 有项目看不懂，就说不清哪些版本在用；一个项目都没找到，也不能断定旧版本没人用
        if !projects.isComplete || used.isEmpty { selection.ruleReasons.append(BlockReason(.currentVersionUnknown)) }

        if inUse {
            for name in names where isUsed(name) { selection.candidates.append(Candidate(name: name, targets: targets[name]!)) }
            for shared in Self.sharedGradleCaches {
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

// MARK: - 只看写法

private extension ToolVersion {
    static func grok(_ name: String) -> ToolVersion? { middle(of: name, prefix: "grok-", suffix: "-macos-aarch64").flatMap(semantic) }
}

private extension CandidateSelector {
    static let sharedGradleCaches = ["modules-2", "build-cache-1"]

    static func gradleVersion(distribution name: String) -> String? {
        GradleProjects.distribution(name).flatMap { ["bin", "all"].contains($0.kind) ? $0.version : nil }
    }

    static func gradleVersion(at target: [String]) -> String? {
        switch target.count {
        case 2 where ["caches", "daemon"].contains(target[0]): target[1]
        case 3 where target[0] == "wrapper" && target[1] == "dists": gradleVersion(distribution: target[2])
        default: nil
        }
    }
}

extension CleanRule {
    /// 这条规则有没有可能用这个名称列出这几个处理对象（相对根目录的路径）。只看写法，不读磁盘。
    /// 审计日志里的记录要先过这一关，才能据此访问磁盘或放回原处。
    func couldList(_ name: String, targets: [[String]]) -> Bool {
        let isItself = targets == [[name]]
        return switch selector {
        case .children(_, _, let matching), .byRecency(let matching), .launcherFiles(let matching): isItself && matching(name)
        case .nested(let parent, let matching):
            targets.count == 1 && targets[0].count == 2 && parent(targets[0][0]) && matching(targets[0][1]) && targets[0].joined(separator: "/") == name
        case .claudeVersions:
            ToolVersion.semantic(name) != nil && (isItself || targets.count == 2 && targets[0] == [name] && targets[1].count == 2
                && targets[1][0] == "bundles" && targets[1][1].hasPrefix(name + "@"))
        case .cursorVersions: isItself && ToolVersion.dated(middle(of: name, prefix: ".") ?? name) != nil
        case .grokVersions: isItself && ToolVersion.grok(name) != nil
        case .gradleUnused, .gradleInUse:
            targets == [["caches", name]] && CandidateSelector.sharedGradleCaches.contains(name)
                || ToolVersion.gradle(name) != nil && !targets.isEmpty && Set(targets).count == targets.count
                && targets.allSatisfy { CandidateSelector.gradleVersion(at: $0) == name }
        }
    }
}
