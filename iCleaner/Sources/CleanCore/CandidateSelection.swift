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
}

struct Selection {
    var candidates: [Candidate] = []
    /// 影响整条规则的问题，例如找不到当前版本
    var ruleReasons: [BlockReason] = []
}

/// 列出根目录下的候选项，并判断哪些版本要保留。只读。
struct CandidateSelector {
    let rule: CleanRule
    let root: DirectoryHandle
    let home: HomeDirectory
    let launchers: LauncherIndex
    let keepLatest: Int
    let idleSince: Date

    func select() throws -> Selection {
        switch rule.selector {
        case .children(let kinds, let matching): try children(kinds: kinds, matching: matching)
        case .claudeVersions: try claudeVersions()
        case .cursorVersions: try cursorVersions()
        }
    }

    private func children(kinds: Set<FileNode.Kind>, matching: (String) -> Bool) throws -> Selection {
        var selection = Selection()
        for name in try root.entryNames() where matching(name) && name != ".DS_Store" {
            let kind = try root.metadata(name).kind
            guard kinds.contains(kind) else {
                selection.candidates.append(Candidate(name: name, targets: [], verdict: .blocked(BlockReason(.unexpectedKind))))
                continue
            }
            selection.candidates.append(Candidate(name: name, targets: [.init(components: [name], kind: kind)]))
        }
        return selection
    }

    // MARK: - Claude CLI

    /// 布局：`versions/<版本>` 链接到 `versions/bundles/<版本>@<哈希>/claude.app/…`；更早的版本直接是一个可执行文件
    private func claudeVersions() throws -> Selection {
        struct Version {
            let name: String
            let version: ToolVersion
            let bundle: String?
            let kind: FileNode.Kind
        }
        var selection = Selection()
        var versions: [Version] = []

        let names = try root.entryNames()
        for name in names where name != ".DS_Store" && name != "bundles" {
            let kind = try root.metadata(name).kind
            if let version = ToolVersion.semantic(name) {
                if kind == .file {
                    versions.append(Version(name: name, version: version, bundle: nil, kind: kind))
                    continue
                }
                if kind == .symlink, let bundle = Self.bundleName(linkTarget: try root.readLink(name), version: name) {
                    versions.append(Version(name: name, version: version, bundle: bundle, kind: kind))
                    continue
                }
            }
            selection.candidates.append(Candidate(name: name, targets: [], verdict: .blocked(BlockReason(.unrecognizedName))))
        }

        let launched = launchers.targets(inside: rule.root)
        let current = versions.filter { version in
            launched.contains { target in
                target[0] == version.name || (target.count > 1 && target[0] == "bundles" && target[1] == version.bundle)
            }
        }
        selection.ruleReasons = currentVersionProblems(found: !current.isEmpty)

        let latest = Set(versions.sorted { $0.version > $1.version }.prefix(keepLatest).map(\.name))
        let newestCurrent = current.map(\.version).max()
        let bundleUsers = Dictionary(grouping: versions.filter { $0.bundle != nil }, by: { $0.bundle! })

        for version in versions {
            var targets = [Candidate.Target(components: [version.name], kind: version.kind)]
            if let bundle = version.bundle { targets.append(.init(components: ["bundles", bundle], kind: .directory)) }
            var candidate = Candidate(name: version.name, targets: targets)
            if current.contains(where: { $0.name == version.name }) {
                candidate.verdict = .kept(BlockReason(.currentVersion))
            } else if latest.contains(version.name) {
                candidate.verdict = .kept(BlockReason(.latestVersion))
            } else if let newestCurrent, version.version > newestCurrent {
                candidate.verdict = .kept(BlockReason(.newerThanCurrent))
            } else if let bundle = version.bundle, bundleUsers[bundle]!.count > 1 {
                candidate.verdict = .blocked(BlockReason(.sharedBundle))
            }
            selection.candidates.append(candidate)
        }

        if names.contains("bundles") {
            for bundle in try root.openChild("bundles").entryNames() where bundle != ".DS_Store" && bundleUsers[bundle] == nil {
                selection.candidates.append(Candidate(
                    name: "bundles/" + bundle, targets: [], verdict: .blocked(BlockReason(.unlinkedBundle))
                ))
            }
        }
        return selection
    }

    /// 只认 `bundles/<同一版本>@…/…` 这种相对链接，其余写法都当作看不懂
    static func bundleName(linkTarget: String, version: String) -> String? {
        guard let target = try? RelativePath(linkTarget), target.components.count >= 2,
              target.components[0] == "bundles", target.components[1].hasPrefix(version + "@") else { return nil }
        return target.components[1]
    }

    // MARK: - cursor-agent

    /// 布局：`versions/<日期>-<哈希>/`。更新时先下载到以 `.` 开头的同名目录，完成后才改名
    private func cursorVersions() throws -> Selection {
        var selection = Selection()
        var versions: [(name: String, version: ToolVersion)] = []
        let current = Set(launchers.targets(inside: rule.root).map { $0[0] })

        for name in try root.entryNames() where name != ".DS_Store" {
            let isStaged = name.hasPrefix(".")
            let kind = try root.metadata(name).kind
            guard kind == .directory, let version = ToolVersion.dated(isStaged ? String(name.dropFirst()) : name) else {
                selection.candidates.append(Candidate(name: name, targets: [], verdict: .blocked(BlockReason(.unrecognizedName))))
                continue
            }
            guard isStaged else {
                versions.append((name, version))
                continue
            }
            var candidate = Candidate(name: name, targets: [.init(components: [name], kind: .directory)])
            if current.contains(name) {
                candidate.verdict = .kept(BlockReason(.currentVersion))
            } else if try root.openChild(name).entryNames().contains("cursor-agent") {
                // 有启动文件就不是没下载完的残留
                candidate.verdict = .blocked(BlockReason(.unrecognizedName))
            }
            selection.candidates.append(candidate)
        }

        let currentVersion = versions.filter { current.contains($0.name) }.map(\.version).max()
        selection.ruleReasons = currentVersionProblems(found: currentVersion != nil)
        if try isCursorUpdating() { selection.ruleReasons.append(BlockReason(.updateInProgress)) }

        let latest = Set(versions.sorted { $0.version > $1.version }.prefix(keepLatest).map(\.name))
        for (name, version) in versions {
            var candidate = Candidate(name: name, targets: [.init(components: [name], kind: .directory)])
            if current.contains(name) {
                candidate.verdict = .kept(BlockReason(.currentVersion))
            } else if latest.contains(name) {
                candidate.verdict = .kept(BlockReason(.latestVersion))
            } else if let currentVersion, version > currentVersion {
                candidate.verdict = .kept(BlockReason(.newerThanCurrent))
            }
            selection.candidates.append(candidate)
        }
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

    private func currentVersionProblems(found: Bool) -> [BlockReason] {
        found && launchers.isComplete ? [] : [BlockReason(.currentVersionUnknown)]
    }
}
