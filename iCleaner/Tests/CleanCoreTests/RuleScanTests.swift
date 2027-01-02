import Darwin
import Foundation
import Testing
@testable import CleanCore

@Suite struct ClaudeRuleTests {
    static let rule = "claude-cli-versions"
    static let root = ".local/share/claude/versions"
    let fake: FakeHome
    init() throws { fake = try FakeHome() }

    private func install(_ version: String, bundle: String? = nil) throws {
        let bundle = bundle ?? "\(version)@abc.def"
        try fake.program("\(Self.root)/bundles/\(bundle)/claude.app/Contents/MacOS/claude", bytes: 20_000)
        try fake.link("\(Self.root)/\(version)", to: "bundles/\(bundle)/claude.app/Contents/MacOS/claude")
    }

    private func launch(_ version: String) throws {
        try fake.link(".local/bin/claude", to: fake.path("\(Self.root)/\(version)"))
    }

    @Test func keepsLatestTwoAndCurrent() async throws {
        for version in ["2.1.9", "2.1.98", "2.1.99", "2.1.100"] { try install(version) }
        try launch("2.1.100")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.names(.kept) == ["2.1.99", "2.1.100"])
        #expect(result.names(.ready) == ["2.1.9", "2.1.98"])

        let item = try #require(result["2.1.9"])
        #expect(item.paths.map(\.description) == ["\(Self.root)/2.1.9", "\(Self.root)/bundles/2.1.9@abc.def"])
        #expect(item.allocatedBytes == 20_480)
    }

    @Test func keepsCurrentEvenIfOldAndEverythingNewer() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3", "2.1.4", "2.1.5"] { try install(version) }
        try launch("2.1.2")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.names(.ready) == ["2.1.1"])
        #expect(result["2.1.2"]?.codes == [.currentVersion])
        #expect(result["2.1.3"]?.codes == [.newerThanCurrent])
    }

    @Test func launcherMayPointIntoBundle() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try fake.link(".local/bin/my-claude", to: "../share/claude/versions/bundles/2.1.1@abc.def/claude.app/Contents/MacOS/claude")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result["2.1.1"]?.codes == [.currentVersion])
        #expect(result.names(.ready).isEmpty)
    }

    @Test func withoutLauncherNothingIsReady() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result["2.1.1"]?.codes == [.currentVersionUnknown])
        #expect(result.names(.ready).isEmpty)
    }

    @Test func runningVersionIsBlocked() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        let running = RunningProcess(id: 42, path: fake.home.path + "/\(Self.root)/bundles/2.1.1@abc.def/claude.app/Contents/MacOS/claude")
        let result = try await fake.scanner(processes: [running]).scan(Self.rule)
        #expect(result["2.1.1"]?.codes == [.inUse])
    }

    @Test func suspiciousEntriesAreBlocked() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3", "2.1.4"] { try install(version) }
        try launch("2.1.4")
        try install("2.0.1", bundle: "2.0.1@shared")
        try fake.link("\(Self.root)/2.0.1-copy", to: "bundles/2.0.1@shared/claude.app/Contents/MacOS/claude")
        try fake.link("\(Self.root)/2.0.0", to: "/bin/ls")
        try fake.file("\(Self.root)/bundles/2.1.5@new/claude.app/x")
        try fake.file("\(Self.root)/notes.txt")
        try fake.link("\(Self.root)/2.0.2", to: "bundles/2.0.2@gone/claude.app/x")

        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.names(.ready) == ["2.1.1", "2.1.2"])
        // 看不懂的链接也在用这个实体，移走会让它失效
        #expect(result["2.0.1"]?.codes == [.sharedBundle])
        #expect(result["2.0.0"]?.codes == [.unrecognizedName])
        #expect(result["2.0.1-copy"]?.codes == [.unrecognizedName])
        #expect(result["bundles/2.1.5@new"]?.codes == [.unlinkedBundle])
        #expect(result["notes.txt"]?.codes == [.unrecognizedName])
        #expect(result["2.0.2"]?.codes.contains(.incompleteInstall) == true)
    }

    @Test func sharedBundleIsFoundDespiteCase() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.link("\(Self.root)/pinned", to: "bundles/2.1.1@ABC.DEF/claude.app/Contents/MacOS/claude")
        #expect(try await fake.scanner().scan(Self.rule)["2.1.1"]?.codes == [.sharedBundle])
    }

    @Test func versionUsedByAnotherLinkIsBlocked() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.link("\(Self.root)/stable", to: "2.1.1")
        #expect(try await fake.scanner().scan(Self.rule)["2.1.1"]?.codes == [.sharedBundle])
    }

    @Test func brokenVersionsDoNotTakeKeptSlots() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.link("\(Self.root)/2.1.4", to: "bundles/2.1.4@gone/claude.app/x")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.names(.kept) == ["2.1.2", "2.1.3"])
        #expect(result["2.1.4"]?.codes.contains(.incompleteInstall) == true)
    }

    @Test func brokenCurrentVersionBlocksRule() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try fake.link("\(Self.root)/2.1.4", to: "bundles/2.1.4@gone/claude.app/x")
        try launch("2.1.4")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.reasons.map(\.code) == [.currentVersionUnknown])
        #expect(result.names(.ready).isEmpty)
    }

    @Test func launcherMayGoThroughSeveralLinks() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try fake.link("opt/claude-link", to: fake.path("\(Self.root)/2.1.1"))
        try fake.link(".local/bin/claude", to: "../../opt/claude-link")
        #expect(try await fake.scanner().scan(Self.rule)["2.1.1"]?.codes == [.currentVersion])
    }

    @Test func unreadableLauncherDirectoryBlocksRule() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.link(".grok/bin/x", to: "nowhere")
        chmod(fake.path(".grok/bin"), 0)
        defer { chmod(fake.path(".grok/bin"), 0o700) }
        #expect(try await fake.scanner().scan(Self.rule).reasons.map(\.code) == [.launchersUnreadable])
    }

    /// 只看终点看不出它依赖旧版本
    @Test func launcherPassingThroughOldBundleIsCounted() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.map(\.name) == ["2.1.1"])
        try fake.link("\(Self.root)/pinned", to: "bundles/2.1.1@abc.def/../2.1.3@abc.def/claude.app/Contents/MacOS/claude")
        try fake.link(".local/bin/pinned", to: fake.path("\(Self.root)/pinned"))
        #expect(try await fake.scanner().scan(Self.rule).names(.ready).isEmpty)
        #expect(try await fake.scanner().recheck(approved).count == 1)
    }

    /// 要保留的新版本里面有链接指向旧版本
    @Test func linkInsideKeptBundleIsCounted() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        let approved = try await fake.scanner().scan().readyItems
        try fake.link("\(Self.root)/bundles/2.1.3@abc.def/claude.app/lib/pinned", to: "../../../2.1.1@abc.def/claude.app/Contents/MacOS/claude")
        #expect(try await fake.scanner().scan(Self.rule)["2.1.1"]?.codes == [.sharedBundle])
        #expect(try await fake.scanner().recheck(approved).values.map(\.code) == [.sharedBundle])
    }

    /// 旧版本自己内部的链接不算别人在用
    @Test func linkInsideOwnBundleIsNotShared() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.link("\(Self.root)/bundles/2.1.1@abc.def/claude.app/current", to: "Contents/MacOS")
        #expect(try await fake.scanner().scan(Self.rule).names(.ready) == ["2.1.1"])
    }

    /// 磁盘不区分大小写，目录实际叫 `Bundles` 时链接照样能用
    @Test func bundlesDirectoryIsFoundDespiteCase() async throws {
        try fake.directory("\(Self.root)/Bundles")
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        #expect(try await fake.scanner().scan(Self.rule).names(.ready) == ["2.1.1"])
        try fake.link("\(Self.root)/Bundles/pinned", to: "2.1.1@abc.def")
        try fake.file("\(Self.root)/Bundles/2.1.5@new/x")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result["2.1.1"]?.codes == [.sharedBundle])
        #expect(result["bundles/2.1.5@new"]?.codes == [.unlinkedBundle])
    }

    /// 链接指向主目录外不能访问的位置，说不清它有没有绕回来
    @Test(arguments: [false, true]) func linkToUnknownPlaceBlocksRule(_ exists: Bool) async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        if exists { try FileManager.default.createDirectory(at: fake.outside, withIntermediateDirectories: true) }
        try fake.link("\(Self.root)/2.0.0", to: fake.outside.path)
        #expect(try await fake.scanner().scan(Self.rule).reasons == [BlockReason(.linksUnreadable, "2.0.0")])
    }

    /// 同一个链接有两个名称，移走一个，另一个就断了
    @Test func hardLinkedVersionLinkIsAnotherUser() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.map(\.name) == ["2.1.1"])
        #expect(linkat(AT_FDCWD, fake.path("\(Self.root)/2.1.1"), AT_FDCWD, fake.path("\(Self.root)/pinned"), 0) == 0)
        #expect(try await fake.scanner().scan(Self.rule)["2.1.1"]?.codes == [.sharedBundle])
        #expect(try await fake.scanner().recheck(approved).values.map(\.code) == [.sharedBundle])
    }

    /// 自己留了认不出版本的回退程序，并且有入口启动它：不知道该从哪个版本开始保留
    @Test(arguments: ["2.0.9-backup", "\u{301}2.0.9-backup"]) func launchedUnknownVersionBlocksRule(_ name: String) async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.program("\(Self.root)/\(name)")
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.map(\.name) == ["2.1.1"])
        #expect(try await fake.scanner().scan(Self.rule)[name]?.codes == [.unrecognizedName])
        try fake.link(".local/bin/claude-rollback", to: fake.path("\(Self.root)/\(name)"))
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.reasons.map(\.code) == [.currentVersionUnknown])
        #expect(result.names(.ready).isEmpty)
        #expect(try await fake.scanner().recheck(approved).values.map(\.code) == [.currentVersionUnknown])
    }

    /// 版本目录最上层的 `.git`，不管是文件还是目录
    @Test(arguments: ["", "/HEAD"]) func gitInVersionsBlocksRule(_ inside: String) async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.file("\(Self.root)/.git\(inside)")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.reasons == [BlockReason(.linksUnreadable, ".git")])
        #expect(result[".git"]?.codes == [.unrecognizedName, .linksUnreadable])
    }

    /// 旧程序包旁边有个看着一样的目录，里面的链接指向旧程序包
    @Test func lookalikeBundleIsAnotherUser() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.link("\(Self.root)/bundles/2.1.1@abc.def\u{200B}/pin", to: "../2.1.1@abc.def/claude.app")
        try fake.file("\(Self.root)/bundles\u{200B}/notes")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result["2.1.1"]?.codes == [.sharedBundle])
        #expect(result["bundles\u{200B}"]?.codes == [.unrecognizedName])
        #expect(result["bundles/2.1.1@abc.def\u{200B}"]?.codes == [.unlinkedBundle])
    }

    /// 有执行位，但对当前用户无效
    @Test func programOnlyOthersMayRunIsIncomplete() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        let approved = try await fake.scanner().scan().readyItems
        chmod(fake.path("\(Self.root)/bundles/2.1.3@abc.def/claude.app/Contents/MacOS/claude"), 0o645)
        #expect(try await fake.scanner().scan(Self.rule).reasons.map(\.code) == [.currentVersionUnknown])
        #expect(try await fake.scanner().recheck(approved).values.map(\.code) == [.currentVersionUnknown])
    }

    /// 别名绕到别处再指回来，也算在用
    @Test func aliasThroughAnotherDirectoryIsCounted() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.link(".local/share/claude/pinned", to: "versions/2.1.1")
        try fake.link("\(Self.root)/pinned", to: "../pinned")
        #expect(try await fake.scanner().scan(Self.rule)["2.1.1"]?.codes == [.sharedBundle])
    }

    @Test func linkInsideBundlesIsCounted() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        try fake.link("\(Self.root)/bundles/alias", to: "2.1.1@abc.def")
        #expect(try await fake.scanner().scan(Self.rule)["2.1.1"]?.codes == [.sharedBundle])
    }

    @Test func versionWithoutExecutePermissionIsIncomplete() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        chmod(fake.path("\(Self.root)/bundles/2.1.2@abc.def/claude.app/Contents/MacOS/claude"), 0o644)
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result["2.1.2"]?.codes == [.incompleteInstall])
        #expect(result["2.1.1"]?.codes == [.latestVersion])
    }

    @Test func scriptInsideVersionCountsAsRunning() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        let node = RunningProcess(id: 42, path: "/opt/homebrew/bin/node", arguments: ["node", "--x", fake.home.path + "/\(Self.root)/bundles/2.1.1@abc.def/claude.app/index.js"])
        #expect(try await fake.scanner(processes: [node]).scan(Self.rule)["2.1.1"]?.codes == [.inUse])
    }

    @Test func oldSingleFileLayout() async throws {
        try fake.program("\(Self.root)/1.0.1", bytes: 8192)
        for version in ["2.1.1", "2.1.2"] { try install(version) }
        try launch("2.1.2")
        let item = try #require(try await fake.scanner().scan(Self.rule)["1.0.1"])
        #expect(item.state == .ready)
        #expect(item.allocatedBytes == 8192)
    }

    @Test func recentChangesAreBlocked() async throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] { try install(version) }
        try launch("2.1.3")
        // 修改时间改成很久以前也没用，状态变更时间改不了
        let old = [timeval(tv_sec: 1_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)]
        utimes(fake.path("\(Self.root)/bundles/2.1.1@abc.def/claude.app/Contents/MacOS/claude"), old)
        #expect(try await fake.scanner(hoursLater: 23).scan(Self.rule)["2.1.1"]?.codes == [.changedRecently])
        #expect(try await fake.scanner(hoursLater: 25).scan(Self.rule)["2.1.1"]?.state == .ready)
    }
}

@Suite struct CursorRuleTests {
    static let rule = "cursor-agent-versions"
    static let root = ".local/share/cursor-agent/versions"
    let fake: FakeHome

    init() throws {
        fake = try FakeHome()
        for version in ["2026.10.01-aaa", "2026.10.16-bbb", "2026.11.01-ccc"] {
            try fake.program("\(Self.root)/\(version)/cursor-agent")
        }
        try fake.file("\(Self.root)/.2026.12.15-ddd/index.js")
        for name in ["agent", "cursor-agent"] {
            try fake.link(".local/bin/\(name)", to: fake.path("\(Self.root)/2026.10.16-bbb/cursor-agent"))
        }
    }

    @Test func removesOldAndUnfinishedOnly() async throws {
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.names(.ready) == ["2026.10.01-aaa", ".2026.12.15-ddd"])
        #expect(result["2026.10.16-bbb"]?.codes == [.currentVersion])
        #expect(result["2026.11.01-ccc"]?.codes == [.newerThanCurrent])
    }

    @Test func completeHiddenVersionIsNotLeftover() async throws {
        try fake.program("\(Self.root)/.2026.12.16-eee/cursor-agent")
        #expect(try await fake.scanner().scan(Self.rule)[".2026.12.16-eee"]?.codes == [.unrecognizedName])
    }

    @Test func keepsEveryVersionALauncherUses() async throws {
        try fake.link(".local/bin/pinned", to: "../share/cursor-agent/versions/2026.10.01-aaa/cursor-agent")
        #expect(try await fake.scanner().scan(Self.rule)["2026.10.01-aaa"]?.codes == [.currentVersion])
    }

    /// 哈希看不出先后，同一天的都留着
    @Test func sameDayVersionIsKept() async throws {
        try fake.program("\(Self.root)/2026.10.16-000/cursor-agent")
        #expect(try await fake.scanner().scan(Self.rule)["2026.10.16-000"]?.codes == [.sameDateAsCurrent])
    }

    /// 两个入口各用一个版本时，比最旧那个新的都留着
    @Test func everyLauncherCountsWhenComparingDates() async throws {
        try fake.program("\(Self.root)/2026.10.16-000/cursor-agent")
        try fake.program("\(Self.root)/2026.10.20-abc/cursor-agent")
        try fake.link(".local/bin/newer", to: fake.path("\(Self.root)/2026.11.01-ccc/cursor-agent"))
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result["2026.10.16-000"]?.codes == [.sameDateAsCurrent])
        #expect(result["2026.10.20-abc"]?.codes == [.newerThanCurrent])
        #expect(result.names(.ready) == ["2026.10.01-aaa", ".2026.12.15-ddd"])
    }

    /// 版本目录是好的，但入口指的文件不存在或不能启动
    @Test(arguments: ["missing", "index.js", ""]) func brokenLauncherBlocksRule(_ file: String) async throws {
        try fake.file("\(Self.root)/2026.10.16-bbb/index.js")
        try fake.link(".local/bin/other", to: fake.path("\(Self.root)/2026.10.16-bbb/\(file)"))
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.reasons.map(\.code) == [.currentVersionUnknown])
        #expect(result.names(.ready).isEmpty)
    }

    @Test func brokenLauncherIsFoundThroughSeveralLinks() async throws {
        try fake.link("opt/x", to: fake.path("\(Self.root)/2026.10.01-aaa/gone"))
        try fake.link(".local/bin/other", to: "../../opt/x")
        #expect(try await fake.scanner().scan(Self.rule).reasons.map(\.code) == [.currentVersionUnknown])
    }

    /// 启动文件有，但是空的或者是链接，不能当作“没下载完”
    @Test func oddHiddenVersionIsNotLeftover() async throws {
        try fake.file("\(Self.root)/.2026.12.16-eee/cursor-agent", bytes: 0)
        try fake.program("\(Self.root)/.2026.12.17-fff/real")
        try fake.link("\(Self.root)/.2026.12.17-fff/cursor-agent", to: "real")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result[".2026.12.16-eee"]?.codes == [.incompleteInstall])
        #expect(result[".2026.12.17-fff"]?.codes == [.incompleteInstall])
    }

    @Test func versionWithoutProgramIsNotClassified() async throws {
        try fake.file("\(Self.root)/2026.09.01-abc/index.js")
        #expect(try await fake.scanner().scan(Self.rule)["2026.09.01-abc"]?.codes == [.incompleteInstall])
    }

    /// 版本目录里的别名也在用那个版本
    @Test func aliasInsideVersionsIsCounted() async throws {
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.count == 2)
        try fake.link("\(Self.root)/pinned", to: "2026.10.01-aaa/cursor-agent")
        try fake.link("\(Self.root)/unfinished", to: ".2026.12.15-ddd")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result["2026.10.01-aaa"]?.codes == [.sharedBundle])
        #expect(result[".2026.12.15-ddd"]?.codes == [.sharedBundle])
        #expect(try await fake.scanner().recheck(approved).count == 2)
    }

    @Test(arguments: [".2026.99.99-dead", ".2026.1.005-dead", ".02026.1.05-dead", ".2026.001.5-dead"])
    func impossibleDateIsNotLeftover(_ name: String) async throws {
        try fake.file("\(Self.root)/\(name)/notes")
        #expect(try await fake.scanner().scan(Self.rule)[name]?.codes == [.unrecognizedName])
    }

    /// 点后面多一个组合符，不是没下载完的残留
    @Test(arguments: [".x2026.12.15-ddd", ".\u{301}2026.12.15-ddd", ".\u{200D}2026.12.15-ddd", "\u{600}.2026.12.15-ddd"])
    func oddNameIsNotLeftover(_ name: String) async throws {
        try fake.file("\(Self.root)/\(name)/notes.txt")
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result[name]?.codes == [.unrecognizedName])
        #expect(result.names(.ready) == ["2026.10.01-aaa", ".2026.12.15-ddd"])
    }

    /// 只是路过某个版本目录，不能证明它是当前版本
    @Test func launcherOnlyPassingThroughIsNotCurrent() async throws {
        let approved = try await fake.scanner().scan().readyItems
        for name in ["agent", "cursor-agent"] { try FileManager.default.removeItem(atPath: fake.path(".local/bin/" + name)) }
        try fake.program(".local/share/cursor-agent/tool")
        try fake.link(".local/bin/other", to: fake.path("\(Self.root)/2026.10.16-bbb/../../tool"))
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.reasons.map(\.code) == [.currentVersionUnknown])
        #expect(result.names(.ready).isEmpty)
        #expect(result["2026.10.16-bbb"]?.codes == [.usedByLauncher])
        #expect(try await fake.scanner().recheck(approved).count == 2)
    }

    /// 路过旧版本、实际启动新版本：新的是当前版本，旧的也不能清
    @Test func launcherPassingThroughOldVersionKeepsIt() async throws {
        try fake.link(".local/bin/other", to: fake.path("\(Self.root)/2026.10.01-aaa/../2026.10.16-bbb/cursor-agent"))
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result["2026.10.16-bbb"]?.codes == [.currentVersion])
        #expect(result["2026.10.01-aaa"]?.codes == [.usedByLauncher])
    }

    /// 名称只差一个看不见的字符，是别的目录、别的链接，不算自引用
    @Test func lookalikeEntriesAreOtherUsers() async throws {
        let approved = try await fake.scanner().scan().readyItems
        try fake.link("\(Self.root)/2026.10.01-aaa\u{200B}/pin", to: "../2026.10.01-aaa/cursor-agent")
        #expect(try await fake.scanner().scan(Self.rule)["2026.10.01-aaa"]?.codes == [.sharedBundle])
        #expect(try await fake.scanner().recheck(approved).keys.contains { $0.hasSuffix("2026.10.01-aaa") })

        try FileManager.default.removeItem(atPath: fake.path("\(Self.root)/2026.10.01-aaa\u{200B}"))
        #expect(try await fake.scanner().scan(Self.rule)["2026.10.01-aaa"]?.state == .ready)
        try fake.link("\(Self.root)/2026.10.01-aaa\u{200B}", to: "2026.10.01-aaa")
        #expect(try await fake.scanner().scan(Self.rule)["2026.10.01-aaa"]?.codes == [.sharedBundle])
    }

    /// 不进 `.git` 和禁区。里面有没有链接都一样，只要需要进去才能确认，就整条跳过
    @Test(arguments: [".git", "via"], [false, true]) func linkSearchStopsAtForbiddenZones(_ place: String, hasPin: Bool) async throws {
        let approved = try await fake.scanner().scan().readyItems
        let kept = "\(Self.root)/2026.10.16-bbb", old = fake.path("\(Self.root)/2026.10.01-aaa/cursor-agent")
        if place == ".git" {
            try fake.directory("\(kept)/.git")
            if hasPin { try fake.link("\(kept)/.git/pin", to: old) }
        } else {
            try fake.directory(".ssh")
            if hasPin { try fake.link(".ssh/pin", to: old) }
            try fake.link("\(kept)/via", to: fake.path(".ssh/pin"))
        }
        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.reasons == [BlockReason(.linksUnreadable, "2026.10.16-bbb/" + place)])
        #expect(result["2026.10.01-aaa"]?.reasons == result.reasons)
        #expect(try await fake.scanner().recheck(approved).values.map(\.code) == [.linksUnreadable, .linksUnreadable])
    }

    @Test func recentInstallLockBlocksRule() async throws {
        try fake.file(".local/share/cursor-agent/.install.lock", bytes: 0)
        #expect(try await fake.scanner(hoursLater: 48).scan(Self.rule).names(.ready).count == 2)
        let recent = try await fake.scanner(hoursLater: 1).scan(Self.rule)
        #expect(recent.reasons.map(\.code).contains(.updateInProgress))
        #expect(recent.names(.ready).isEmpty)
    }
}

@Suite struct CacheRuleTests {
    let fake: FakeHome
    init() throws { fake = try FakeHome() }

    @Test func picksOnlyDeclaredChildren() async throws {
        let hash = String(repeating: "a", count: 64)
        try fake.file("Library/Caches/Homebrew/downloads/\(hash)--a.tar.gz")
        try fake.file("Library/Caches/Homebrew/downloads/\(hash)--b.tar.gz.incomplete")
        try fake.file("Library/Caches/Homebrew/downloads/my-notes.txt")
        try fake.file("Library/Caches/Homebrew/api/formula.json")
        try fake.file(".npm/_cacache/index/x")
        try fake.file(".npm/_npx/0123456789abcdef/x")
        try fake.file(".npm/_npx/mine/x")
        try fake.file("Library/Caches/pip/http-v2/x")
        try fake.file("Library/Caches/pip/wheels/x")
        try fake.file("Library/Caches/node-gyp/22.1.0/include/node.h")
        try fake.file("Library/Caches/node-gyp/mine/x")
        try fake.file("Library/Caches/ms-playwright/chromium_headless_shell-1187/x")
        try fake.file("Library/Caches/ms-playwright/.links/x")
        try fake.file("Library/Caches/ms-playwright/backup-2026/x")

        let report = try await fake.scanner().scan()
        #expect(Set(report.readyItems.map(\.id)) == [
            "homebrew-downloads/\(hash)--a.tar.gz", "npm-cacache/_cacache", "pip-http/http-v2",
            "node-gyp-headers/22.1.0", "playwright-browsers/chromium_headless_shell-1187", "npx-cache/0123456789abcdef",
        ])
        let blocked = report.results.flatMap(\.items).filter { $0.codes == [.unrecognizedName] }
        #expect(Set(blocked.map(\.name)) == ["\(hash)--b.tar.gz.incomplete", "my-notes.txt", "mine", "backup-2026"])
    }

    @Test func redirectedRootIsBlocked() async throws {
        try FileManager.default.createDirectory(at: fake.outside.appending(path: "downloads"), withIntermediateDirectories: true)
        try Data(count: 9000).write(to: fake.outside.appending(path: "downloads/precious"))
        try fake.link("Library/Caches/Homebrew", to: fake.outside.path)
        let result = try await fake.scanner().scan("homebrew-downloads")
        #expect(result.access == .blocked)
        #expect(result.reasons == [BlockReason(.symlinkInPath)])
        #expect(result.items.isEmpty)
    }

    @Test func linkInsteadOfCacheDirectoryIsBlocked() async throws {
        try fake.link(".npm/_cacache", to: fake.outside.path)
        let item = try #require(try await fake.scanner().scan("npm-cacache")["_cacache"])
        #expect(item.state == .blocked)
        #expect(item.codes == [.unexpectedKind])
    }

    @Test func missingAndUnreadableAreDifferent() async throws {
        #expect(try await fake.scanner().scan("npm-cacache").access == .notFound)
        try fake.file(".npm/_cacache/x")
        chmod(fake.path(".npm"), 0)
        defer { chmod(fake.path(".npm"), 0o700) }
        #expect(try await fake.scanner().scan("npm-cacache").access == .permissionDenied)
    }

    @Test func partlyUnreadableItemIsBlocked() async throws {
        try fake.file(".npm/_cacache/a/x")
        chmod(fake.path(".npm/_cacache/a"), 0)
        defer { chmod(fake.path(".npm/_cacache/a"), 0o700) }
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.unreadable])
    }

    @Test func itemContainingRepositoryOrSpecialFileIsBlocked() async throws {
        try fake.file(".npm/_cacache/tmp/clone/.git/HEAD")
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.protectedInside])
        try fake.file("Library/Caches/pip/http/a")
        #expect(mkfifo(fake.path("Library/Caches/pip/http/pipe"), 0o600) == 0)
        #expect(try await fake.scanner().scan("pip-http")["http"]?.codes == [.unknownType])
    }

    @Test func unknownProcessStateBlocksEverything() async throws {
        try fake.file(".npm/_cacache/x")
        let result = try await fake.scanner(processesComplete: false).scan("npm-cacache")
        #expect(result["_cacache"]?.codes == [.usageUnknown])
    }

    @Test(arguments: [
        (["npm install"], 0.0, true),
        (["node", "/opt/homebrew/bin/npm", "ci"], 9999, true),
        (["npm exec some-mcp@1.0"], 1, true),
        (["npm exec some-mcp@1.0"], 60, false),
        (["npm run dev"], 60, false),
        (["node", "/opt/homebrew/bin/npx", "x"], 60, false),
        (["node", "--no-warnings", "--max-old-space-size=4096", "/x/npm-cli.js", "ci"], 60, true),
        (["node", "/x/npm-cli.js", "install", "run"], 60, true),
        (["npm install run"], 60, true),
        // 选项的值恰好叫 run，不能当成长期服务
        (["node", "/x/npm-cli.js", "--workspace", "run", "install"], 60, true),
        (["npm --workspace run install"], 60, true),
        (["node", "server.js"], 0, false),
        (["node", "/x/npm-notes/index.js"], 0, false),
    ] as [([String], Double, Bool)])
    func npmUsage(_ arguments: [String], minutes: Double, busy: Bool) {
        let now = Date()
        let process = RunningProcess(id: 1, path: "/opt/homebrew/bin/node", arguments: arguments, startedAt: now.addingTimeInterval(-minutes * 60))
        #expect(ToolSignature.npm.matches(process, now: now) == busy)
    }

    /// 只差等一等的，要说得出什么时候可以；到了那个时间真的可以
    @Test func waitingItemsSayWhen() async throws {
        try fake.file(".npm/_cacache/x")
        func server(minutesAgo: Double, hoursLater: Double) -> RunningProcess {
            RunningProcess(id: 7, path: "/opt/homebrew/bin/node", arguments: ["npm exec some-mcp@1.0"], startedAt: Date().addingTimeInterval(hoursLater * 3600 - minutesAgo * 60))
        }
        // 刚变动过：缓存要等 1 小时
        let fresh = try await fake.scanner(hoursLater: 0.5).scan("npm-cacache"), item = try #require(fresh["_cacache"])
        let changed = try #require(item.latestChange)
        #expect(item.remedy == .init(needsQuit: false, after: changed + 3600))
        #expect(fresh.readyAfter == changed + 3600)
        #expect(try await fake.scanner(hoursLater: 1.01).scan("npm-cacache")["_cacache"]?.state == .ready)

        // 服务刚启动 4 分钟：再过 6 分钟；和上面的同时存在时取晚的那个
        let starting = try await fake.scanner(processes: [server(minutesAgo: 4, hoursLater: 5)], hoursLater: 5).scan("npm-cacache")
        #expect(starting["_cacache"]?.codes == [.inUse])
        let wait = try #require(starting.readyAfter).timeIntervalSinceNow - 5 * 3600
        #expect(abs(wait - 6 * 60) < 30)
        #expect(starting.reasons[0].message == "正在使用：npm 刚启动的服务（进程 7）")
        let both = try await fake.scanner(processes: [server(minutesAgo: 1, hoursLater: 0.9)], hoursLater: 0.9).scan("npm-cacache")
        #expect(both["_cacache"]?.codes.count == 2)
        #expect(abs(try #require(both.readyAfter).timeIntervalSinceNow - 0.9 * 3600 - 9 * 60) < 30)
    }

    /// 说不准什么时候用完的，不能写时间
    @Test func unpredictableUseHasNoTime() async throws {
        try fake.file(".npm/_cacache/x")
        func process(_ id: Int32, _ title: String) -> RunningProcess {
            RunningProcess(id: id, path: "/opt/homebrew/bin/node", arguments: [title], startedAt: Date().addingTimeInterval(48 * 3600 - 60))
        }
        for running in [[process(1, "npm install x")], [process(2, "npm exec some-mcp"), process(1, "npm install x")]] {
            let result = try await fake.scanner(processes: running).scan("npm-cacache")
            #expect(result["_cacache"]?.remedy == .init(needsQuit: true, after: nil))
            #expect(result.readyAfter == nil)
        }
        // 查不全谁在用、里面有问题的，等也没用
        #expect(try await fake.scanner(processesComplete: false).scan("npm-cacache")["_cacache"]?.remedy == nil)
        #expect(mkfifo(fake.path(".npm/_cacache/pipe"), 0o600) == 0)
        #expect(try await fake.scanner(hoursLater: 0.5).scan("npm-cacache")["_cacache"]?.remedy == nil)
    }

    @Test(arguments: [
        (ToolSignature.pip, "/usr/bin/python3", ["python3", "-I", "-u", "-m", "pip", "install", "x"], true),
        (.pip, "/usr/bin/python3.14", ["python3.14", "/x/bin/pip3.14", "install"], true),
        (.pip, "/usr/bin/python3", ["python3", "-Impip", "install", "x"], true),
        (.pip, "/usr/bin/python3", ["python3", "-m", "pip.__main__", "install", "x"], true),
        (.pip, "/usr/bin/python3", ["python3", "-Impip.__main__", "install", "x"], true),
        (.pip, "/usr/bin/python3", ["python3", "-mpip3"], true),
        (.pip, "/usr/bin/python3", ["python3", "pipeline.py"], false),
        (.pip, "/usr/bin/python3", ["python3", "-m", "pipx_helper"], false),
        (.homebrew, "/bin/bash", ["/bin/bash", "-p", "/opt/homebrew/Library/Homebrew/brew.sh", "upgrade"], true),
        (.nodeGyp, "/opt/homebrew/bin/node", ["node", "--a", "--b", "/x/node-gyp.js", "rebuild"], true),
        (.gradle, "/jdk/bin/java", ["java", "-Xmx2g", "-cp", "/x/gradle-daemon-main-9.8.2.jar", "org.gradle.launcher.daemon.bootstrap.GradleDaemon"], true),
        (.gradle, "/jdk/bin/java", ["java", "-jar", "app.jar"], false),
    ] as [(ToolSignature, String, [String], Bool)])
    func toolSignatures(_ tool: ToolSignature, path: String, arguments: [String], busy: Bool) {
        #expect(tool.matches(RunningProcess(id: 1, path: path, arguments: arguments), now: Date()) == busy)
    }

    /// 参数里的相对路径、`--选项=路径`，以及当前目录，都算在用
    @Test(arguments: [
        ([".npm/_npx/0123456789abcdef/x.js"], ""),
        (["../_npx/0123456789abcdef/x.js"], "/.npm/_cacache"),
        (["--require=./0123456789ABCDEF/x.js"], "/.npm/_npx"),
        (["x.js"], "/.npm/_npx/0123456789abcdef"),
    ]) func relativePathsCountAsRunning(_ arguments: [String], directory: String) async throws {
        try fake.file(".npm/_npx/0123456789abcdef/x.js")
        let node = RunningProcess(id: 8, path: "/opt/homebrew/bin/node", arguments: ["node"] + arguments, workingDirectory: fake.home.path + directory)
        #expect(try await fake.scanner(processes: [node]).scan("npx-cache")["0123456789abcdef"]?.codes == [.inUse])
        let elsewhere = RunningProcess(id: 8, path: "/opt/homebrew/bin/node", arguments: ["node", "x.js"], workingDirectory: fake.home.path)
        #expect(try await fake.scanner(processes: [elsewhere]).scan("npx-cache")["0123456789abcdef"]?.state == .ready)
    }

    /// 路径紧跟在选项后面，或者文件名里本来就有等号
    @Test(arguments: [
        ("node-gyp-headers", "Library/Caches/node-gyp/22.1.0/include/node/node.h", "-ILibrary/Caches/node-gyp/22.1.0/include/node", ""),
        ("node-gyp-headers", "Library/Caches/node-gyp/22.1.0/include/node/node.h", "-I../Caches/node-gyp/22.1.0/include/node", "/Library/Logs"),
        ("agy-old", ".local/bin/agy.a=b.old", ".local/bin/agy.a=b.old", ""),
        // 进程启动后换过目录，相对路径其实是从主目录算的
        ("npx-cache", ".npm/_npx/0123456789abcdef/x.js", ".npm/_npx/0123456789abcdef/x.js", "/Work/app"),
    ]) func pathsInsideOptionsCountAsRunning(_ rule: String, file: String, argument: String, directory: String) async throws {
        try fake.program(file)
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.map(\.ruleID) == [rule])
        let process = RunningProcess(id: 8, path: "/usr/bin/clang", arguments: ["clang", argument], workingDirectory: fake.home.path + directory)
        let busy = fake.scanner(processes: [process])
        #expect(try await busy.scan().readyItems.isEmpty)
        #expect(try await busy.recheck(approved).values.map(\.code) == [.inUse])
    }

    /// 同一个目录的各种等价写法
    @Test(arguments: [
        "-ILibrary/Caches/node-gyp/./22.1.0/include/node", "-ILibrary/Caches/node-gyp//22.1.0/include/node",
        "-ILibrary/Caches/pip/../node-gyp/22.1.0/include/node", "-I./Library/Caches/node-gyp/22.1.0", "-Ix/../../home/Library/Caches/node-gyp/22.1.0",
        "--include=a:Library//Caches/./node-gyp/22.1.0", "cc -ILibrary/Caches/node-gyp/./22.1.0/include x.c",
        "-I./\u{301}x/../Library/Caches/node-gyp/22.1.0", "--a=\u{301}b,Library/Caches/node-gyp/22.1.0/\u{301}x",
        "file:///x/Library/Caches/node%2Dgyp/22.1.0/a.h", "Library/Caches/node\\-gyp/22.1.0",
    ]) func equivalentSpellingsCountAsRunning(_ argument: String) async throws {
        try fake.file("Library/Caches/node-gyp/22.1.0/include/node/node.h")
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.map(\.name) == ["22.1.0"])
        let busy = fake.scanner(processes: [RunningProcess(id: 8, path: "/usr/bin/clang", arguments: ["clang", argument], workingDirectory: fake.home.path)])
        #expect(try await busy.scan("node-gyp-headers")["22.1.0"]?.codes == [.inUse])
        #expect(try await busy.recheck(approved).values.map(\.code) == [.inUse])
    }

    /// 从当前目录退几级再进去，整理后只剩最后一小段
    @Test func climbingPathsCountAsRunning() async throws {
        try fake.file("Library/Caches/node-gyp/22.1.0/x")
        let clang = RunningProcess(id: 8, path: "/usr/bin/clang", arguments: ["clang", "-I../a/.././../22.1.0//include"], workingDirectory: fake.path("Library/Caches/node-gyp/21.0.0/include"))
        #expect(try await fake.scanner(processes: [clang]).scan("node-gyp-headers")["22.1.0"]?.codes == [.inUse])
    }

    /// 名字只是开头相同，不算在用
    @Test func longerNameIsNotTheSamePath() async throws {
        try fake.file("Library/Caches/node-gyp/22.1.0/x")
        let other = RunningProcess(id: 8, path: "/usr/bin/clang", arguments: ["clang", "-ILibrary/Caches/node-gyp/22.1.0-beta/include", "-ILibrary/Caches/node-gyp/./22.1.0-beta/include"], workingDirectory: fake.home.path)
        #expect(try await fake.scanner(processes: [other]).scan("node-gyp-headers")["22.1.0"]?.state == .ready)
    }

    /// 全角数字不是工具自己写的名称
    @Test func fullWidthDigitsAreNotAccepted() async throws {
        try fake.file("Library/Caches/Homebrew/downloads/\(String(repeating: "０", count: 64))--a")
        try fake.file(".npm/_npx/\(String(repeating: "０", count: 16))/x")
        #expect(try await fake.scanner().scan().readyItems.isEmpty)
    }

    /// 入口要穿过禁区时停在外面。里面有没有链接、指向哪里都不看，结果一样
    @Test(arguments: [false, true]) func launcherThroughForbiddenZoneBlocksEverything(_ exists: Bool) async throws {
        try fake.file(".npm/_cacache/x")
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.state == .ready)
        try fake.directory(".ssh")
        if exists { try fake.link(".ssh/pin", to: "/bin/ls") }
        try fake.link(".local/bin/x", to: "../../.ssh/pin")
        let item = try await fake.scanner().scan("npm-cacache")["_cacache"]
        #expect(item?.reasons == [BlockReason(.launchersUnreadable, "~/.local/bin/x")])
    }

    /// 从系统的另一个路径进主目录，也要认出禁区
    @Test func forbiddenZoneIsFoundThroughOtherPath() throws {
        try fake.link(".ssh/pin", to: "/bin/ls")
        let trace = LinkTrace(path: "/System/Volumes/Data" + fake.home.path + "/.ssh/pin", home: fake.home)
        #expect(trace.end == .unknown)
        #expect(trace.places.count == 1)
    }

    /// 入口经过外置磁盘之类的位置：不访问，也就不知道它会不会绕回来，所以都不清
    @Test(arguments: [false, true]) func launcherThroughOtherPlacesBlocksEverything(_ exists: Bool) async throws {
        try fake.file(".npm/_cacache/x")
        try fake.program("opt/tool")
        if exists {
            try FileManager.default.createDirectory(at: fake.outside, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: fake.outside.path + "/hop", withDestinationPath: fake.path("opt/tool"))
        }
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.map(\.name) == ["_cacache"])
        try fake.link(".local/bin/helper", to: fake.outside.path + "/hop")
        #expect(try await fake.scanner().scan().readyItems.isEmpty)
        #expect(try await fake.scanner().recheck(approved).values.map(\.self) == [BlockReason(.launchersUnreadable, "~/.local/bin/helper")])
        let trace = LinkTrace(path: fake.path(".local/bin/helper"), home: fake.home)
        // 走过入口自己的路径，再走到与 outside 同级的上一层为止，没有碰 outside
        #expect(trace.places.count == fake.home.path.split(separator: "/").count * 2 + 2)
    }

    /// 文件名以组合符开头时，它和前面的斜杠在 Swift 里是同一个字符，不能因此漏掉一级
    @Test(arguments: [
        ("../../../\u{301}outside", BlockReason(.launchersUnreadable, "~/.local/bin/x")),
        ("../../src/.git/\u{301}tool", BlockReason(.launchersUnreadable, "~/.local/bin/x")),
        ("../../.npm/_cacache/\u{301}tool", BlockReason(.usedByLauncher)),
    ]) func combiningMarkDoesNotHideALevel(_ target: String, reason: BlockReason) async throws {
        try fake.program(".npm/_cacache/\u{301}tool")
        try fake.program("src/.git/\u{301}tool")
        try FileManager.default.copyItem(atPath: "/bin/ls", toPath: fake.url.deletingLastPathComponent().path + "/\u{301}outside")
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.map(\.name) == ["_cacache"])
        try fake.link(".local/bin/x", to: target)
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.reasons == [reason])
        #expect(try await fake.scanner().recheck(approved).values.map(\.self) == [reason])
    }

    /// 启动目录本身用 Git 管理，不影响清理；`.git` 是链接时说不清
    @Test func launcherDirectoryMayBeRepository() async throws {
        try fake.file(".npm/_cacache/x")
        try fake.file(".local/bin/.git/HEAD")
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.state == .ready)
        try fake.link(".grok/bin/.git", to: "/bin/ls")
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.launchersUnreadable])
    }

    /// 入口读不全时，漏掉的那个可能指向任何一条规则里的内容
    @Test func unreadableLaunchersBlockEveryTier() async throws {
        try fake.program(".npm/_cacache/tool")
        try fake.file("Library/Caches/ms-playwright/chromium-1187/x")
        try fake.file(".android/avd/x")
        for (index, name) in ["a", "b", "c"].enumerated() {
            try fake.file("Library/Application Support/Cursor/CachedData/\(String(repeating: name, count: 40))/\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try fake.link(".local/bin/other", to: "/bin/ls")
        let approved = try await fake.scanner().scan().readyItems
        #expect(Set(approved.map(\.ruleID)) == ["npm-cacache", "playwright-browsers", "cursor-code-cache"])

        chmod(fake.path(".local/bin"), 0)
        defer { chmod(fake.path(".local/bin"), 0o700) }
        let report = try await fake.scanner().scan()
        #expect(report.readyItems.isEmpty)
        #expect(report.results.first { $0.id == "android-avd" }?["avd"]?.state == .reportOnly)
        let problems = try await fake.scanner().recheck(approved)
        #expect(problems.count == 3 && problems.values.allSatisfy { $0.code == .launchersUnreadable })
    }

    @Test func cacheUsedByLauncherIsKept() async throws {
        try fake.program(".npm/_cacache/tool")
        try fake.link(".local/bin/run", to: "../../.npm/_cacache/tool")
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.usedByLauncher])
    }

    /// 两个名字只差一个看不见的字符，是两个目录
    @Test func linkToLookalikeDirectoryIsBlocked() async throws {
        try fake.file(".npm/_cacache/x")
        try fake.file(".npm/_ca\u{200B}cache/outside")
        try fake.link(".npm/_cacache/alias", to: "../_ca\u{200B}cache/outside")
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.linkLeavesItem])
    }

    @Test func toolUsageBlocksItemWithoutLeakingArguments() async throws {
        try fake.file("Library/Caches/pip/http/x")
        let pip = RunningProcess(id: 7, path: "/usr/bin/python3", arguments: ["python3", "-m", "pip", "--token=SECRET"])
        let result = try await fake.scanner(processes: [pip]).scan("pip-http")
        #expect(result["http"]?.codes == [.inUse])
        #expect(result["http"]?.reasons.first?.message.contains("SECRET") == false)
    }
}
