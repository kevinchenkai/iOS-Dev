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
        try fake.file("\(Self.root)/bundles/\(bundle)/claude.app/Contents/MacOS/claude", bytes: 20_000)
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
        try fake.link("\(Self.root)/2.0.0", to: fake.outside.path)
        try fake.file("\(Self.root)/bundles/2.1.5@new/claude.app/x")
        try fake.file("\(Self.root)/notes.txt")
        try fake.link("\(Self.root)/2.0.2", to: "bundles/2.0.2@gone/claude.app/x")

        let result = try await fake.scanner().scan(Self.rule)
        #expect(result.names(.ready) == ["2.1.1", "2.1.2", "2.0.1"])
        #expect(result["2.0.0"]?.codes == [.unrecognizedName])
        #expect(result["2.0.1-copy"]?.codes == [.unrecognizedName])
        #expect(result["bundles/2.1.5@new"]?.codes == [.unlinkedBundle])
        #expect(result["notes.txt"]?.codes == [.unrecognizedName])
        #expect(result["2.0.2"]?.state == .blocked)
    }

    @Test func oldSingleFileLayout() async throws {
        try fake.file("\(Self.root)/1.0.1", bytes: 8192)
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
            try fake.file("\(Self.root)/\(version)/cursor-agent")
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
        try fake.file("\(Self.root)/.2026.12.16-eee/cursor-agent")
        #expect(try await fake.scanner().scan(Self.rule)[".2026.12.16-eee"]?.codes == [.unrecognizedName])
    }

    @Test func keepsEveryVersionALauncherUses() async throws {
        try fake.link(".local/bin/pinned", to: "../share/cursor-agent/versions/2026.10.01-aaa/cursor-agent")
        #expect(try await fake.scanner().scan(Self.rule)["2026.10.01-aaa"]?.codes == [.currentVersion])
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
        try fake.file("Library/Caches/Homebrew/downloads/a.tar.gz")
        try fake.file("Library/Caches/Homebrew/downloads/b.tar.gz.incomplete")
        try fake.file("Library/Caches/Homebrew/api/formula.json")
        try fake.file(".npm/_cacache/index/x")
        try fake.file(".npm/_npx/pkg/x")
        try fake.file("Library/Caches/pip/http-v2/x")
        try fake.file("Library/Caches/pip/wheels/x")
        try fake.file("Library/Caches/node-gyp/22.1.0/include/node.h")
        try fake.file("Library/Caches/node-gyp/mine/x")
        try fake.file("Library/Caches/ms-playwright/chromium_headless_shell-1187/x")
        try fake.file("Library/Caches/ms-playwright/.links/x")

        let report = try await fake.scanner().scan()
        #expect(Set(report.readyItems.map(\.id)) == [
            "homebrew-downloads/a.tar.gz", "npm-cacache/_cacache", "pip-http/http-v2",
            "node-gyp-headers/22.1.0", "playwright-browsers/chromium_headless_shell-1187",
        ])
        #expect(report.results.first { $0.id == "npx-cache" }?["_npx"]?.state == .reportOnly)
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
        (["node", "server.js"], 0, false),
        (["node", "/x/npm-notes/index.js"], 0, false),
    ] as [([String], Double, Bool)])
    func npmUsage(_ arguments: [String], minutes: Double, busy: Bool) {
        let now = Date()
        let process = RunningProcess(id: 1, path: "/opt/homebrew/bin/node", arguments: arguments, startedAt: now.addingTimeInterval(-minutes * 60))
        #expect(ToolSignature.npm.matches(process, now: now) == busy)
    }

    @Test func toolUsageBlocksItemWithoutLeakingArguments() async throws {
        try fake.file("Library/Caches/pip/http/x")
        let pip = RunningProcess(id: 7, path: "/usr/bin/python3", arguments: ["python3", "-m", "pip", "--token=SECRET"])
        let result = try await fake.scanner(processes: [pip]).scan("pip-http")
        #expect(result["http"]?.codes == [.inUse])
        #expect(result["http"]?.reasons.first?.message.contains("SECRET") == false)
    }
}
