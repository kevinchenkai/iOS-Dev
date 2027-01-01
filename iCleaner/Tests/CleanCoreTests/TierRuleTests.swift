import Foundation
import Testing
@testable import CleanCore

@Suite struct GradleRuleTests {
    let fake: FakeHome

    init() throws {
        fake = try FakeHome()
        for version in ["8.11.1", "9.8.2", "10.0"] { try fake.file(".gradle/caches/\(version)/x") }
        try fake.file(".gradle/wrapper/dists/gradle-8.11.1-bin/hash/gradle-8.11.1/bin/gradle")
        try fake.file(".gradle/wrapper/dists/gradle-9.8.2-all/hash/x")
        try fake.file(".gradle/daemon/8.11.1/daemon.log")
        for name in ["modules-2", "build-cache-1", "jars-9"] { try fake.file(".gradle/caches/\(name)/x") }
        try fake.file(".gradle/gradle.properties")
    }

    private func project(_ path: String, _ version: String) throws {
        try fake.text("Work/\(path)/gradle/wrapper/gradle-wrapper.properties",
                      "distributionUrl=https\\://services.gradle.org/distributions/gradle-\(version)-all.zip\n")
    }

    @Test func onlyUnusedOldVersionIsSelected() async throws {
        try project("android/app", "9.8.2")
        let result = try await fake.scanner().scan("gradle-unused")
        #expect(result.names(.ready) == ["8.11.1"])
        #expect(result["8.11.1"]?.paths.map(\.description) == [
            ".gradle/caches/8.11.1", ".gradle/wrapper/dists/gradle-8.11.1-bin", ".gradle/daemon/8.11.1",
        ])
        #expect(result["9.8.2"]?.codes == [.usedByProject])
        #expect(result["10.0"]?.codes == [.newerThanCurrent])
    }

    /// 工作树常放在隐藏目录里
    @Test(arguments: ["deep", ".worktrees", ".claude/worktrees", "build"]) func everyProjectCounts(_ hidden: String) async throws {
        try project("a", "9.8.2")
        try project("\(hidden)/b/c/d", "8.11.1")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready).isEmpty)
    }

    @Test func unknownUsageBlocksRule() async throws {
        // 没有 Work、有 Work 但没有项目，都说不清谁在用，公共缓存也不能清
        for rule in ["gradle-unused", "gradle-in-use"] { #expect(try await fake.scanner().scan(rule).reasons.map(\.code) == [.currentVersionUnknown]) }
        try fake.directory("Work/empty")
        for rule in ["gradle-unused", "gradle-in-use"] { #expect(try await fake.scanner().scan(rule).names(.ready).isEmpty) }
        try project("a", "9.8.2")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready) == ["8.11.1"])
        // 有一个项目看不懂，就不能断定旧版本没人用
        try fake.text("Work/b/gradle/wrapper/gradle-wrapper.properties", "distributionUrl=https\\://example.com/custom.zip")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready).isEmpty)
        #expect(try await fake.scanner().scan("gradle-in-use").names(.ready).isEmpty)
    }

    @Test(arguments: ["gradle-custom-bin.zip", "gradle-8.11-rc-1-bin.zip"]) func unusualDistributionBlocksRule(_ file: String) async throws {
        try project("a", "9.8.2")
        try fake.text("Work/b/gradle/wrapper/gradle-wrapper.properties", "distributionUrl=https\\://example.com/\(file)")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready).isEmpty)
    }

    /// 大小写不同的文件名，Gradle 一样能读到
    @Test func wrapperNameIgnoresCase() async throws {
        try project("a", "9.8.2")
        try fake.text("Work/b/gradle/wrapper/GRADLE-WRAPPER.PROPERTIES", "distributionUrl=https\\://x/gradle-8.11.1-bin.zip")
        let result = try await fake.scanner().scan("gradle-unused")
        #expect(result["8.11.1"]?.codes == [.usedByProject])
    }

    /// 看着像但 Gradle 读不到的文件，不能证明有项目；夹在真项目中间时也说不清
    @Test(arguments: ["gradle-wrapper\u{200B}.properties", "gradle-wrapper.propertie\u{200B}s"]) func lookalikeWrapperProvesNothing(_ name: String) async throws {
        try fake.text("Work/app/gradle/wrapper/\(name)", "distributionUrl=https\\://x/gradle-9.8.2-bin.zip")
        for rule in ["gradle-unused", "gradle-in-use"] {
            let result = try await fake.scanner().scan(rule)
            #expect(result.reasons.map(\.code) == [.currentVersionUnknown])
            #expect(result.names(.ready).isEmpty)
        }
        try project("a", "9.8.2")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready).isEmpty)
    }

    /// 只有真正的 `node_modules` 才跳过
    @Test func lookalikeSkippedDirectoriesAreNotIgnored() async throws {
        try project("a", "9.8.2")
        try project("node_modules/x", "8.11.1")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready) == ["8.11.1"])
        try project("node_modules\u{200B}/x", "8.11.1")
        #expect(try await fake.scanner().scan("gradle-unused")["8.11.1"]?.codes == [.usedByProject])
        try fake.directory("Work/.git\u{200B}")
        #expect(try await fake.scanner().scan("gradle-unused").reasons.map(\.code) == [.currentVersionUnknown])
    }

    @Test func linkedPropertiesBlockRule() async throws {
        try project("a", "9.8.2")
        try fake.link("Work/b/gradle/wrapper/gradle-wrapper.properties", to: "../../../a/gradle/wrapper/gradle-wrapper.properties")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready).isEmpty)
        #expect(try await fake.scanner().scan("gradle-in-use").names(.ready).isEmpty)
    }

    /// 名字多出几个横线，不是 Gradle 自己建的目录
    @Test func oddDistributionDirectoryIsLeftOut() async throws {
        try project("a", "9.8.2")
        try fake.file(".gradle/wrapper/dists/gradle--8.11.1--bin-/notes")
        #expect(try await fake.scanner().scan("gradle-unused")["8.11.1"]?.paths.map(\.description) == [
            ".gradle/caches/8.11.1", ".gradle/wrapper/dists/gradle-8.11.1-bin", ".gradle/daemon/8.11.1",
        ])
    }

    @Test func linkedSharedCacheIsListedAsBlocked() async throws {
        try project("a", "9.8.2")
        try FileManager.default.moveItem(atPath: fake.path(".gradle/caches/modules-2"), toPath: fake.path("elsewhere"))
        try fake.link(".gradle/caches/modules-2", to: "../../elsewhere")
        #expect(try await fake.scanner().scan("gradle-in-use")["modules-2"]?.codes == [.unexpectedKind])
    }

    @Test func oversizedPropertiesBlockRule() async throws {
        try project("a", "9.8.2")
        let official = "distributionUrl=https\\://services.gradle.org/distributions/gradle-9.8.2-all.zip\n"
        try fake.text("Work/b/gradle/wrapper/gradle-wrapper.properties", official + String(repeating: "#", count: 70_000))
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready).isEmpty)
    }

    @Test func runningDaemonBlocks() async throws {
        try project("a", "9.8.2")
        let daemon = RunningProcess(id: 5, path: "/jdk/bin/java", arguments: ["java", "-cp", "x.jar", "org.gradle.launcher.daemon.bootstrap.GradleDaemon"])
        #expect(try await fake.scanner(processes: [daemon]).scan("gradle-unused")["8.11.1"]?.codes == [.inUse])
    }

    @Test func currentCachesAreOffered() async throws {
        try project("a", "9.8.2")
        let result = try await fake.scanner().scan("gradle-in-use")
        #expect(result.names(.ready) == ["9.8.2", "modules-2", "build-cache-1"])
        #expect(result.rule.tier == .yourCall)
    }
}

@Suite struct LeftoverRuleTests {
    let fake: FakeHome
    init() throws { fake = try FakeHome() }

    @Test func grokKeepsCurrentAndUnknownNames() async throws {
        for name in ["grok-1.0.97-macos-aarch64", "grok-1.0.100-macos-aarch64", "grok-macos-aarch64"] { try fake.program(".grok/downloads/" + name) }
        try fake.link(".grok/bin/grok", to: "../downloads/grok-1.0.100-macos-aarch64")
        let result = try await fake.scanner().scan("grok-versions")
        #expect(result.names(.ready) == ["grok-1.0.97-macos-aarch64"])
        #expect(result["grok-1.0.100-macos-aarch64"]?.codes == [.currentVersion])
        #expect(result["grok-macos-aarch64"]?.codes == [.unrecognizedName])
    }

    @Test func compileCacheKeepsMostRecentTwo() async throws {
        let root = "Library/Application Support/Cursor/CachedData"
        let names = ["d", "a", "c"].map { String(repeating: $0, count: 40) }
        for name in names {
            try fake.file("\(root)/\(name)/chrome/x")
            try await Task.sleep(for: .milliseconds(20))
        }
        try fake.file("\(root)/notes/x")
        let result = try await fake.scanner().scan("cursor-code-cache")
        #expect(result.names(.ready) == [names[0]])
        #expect(result.names(.kept) == [names[1], names[2]])
        #expect(result["notes"]?.codes == [.unrecognizedName])

        let cursor = RunningProcess(id: 4, path: "/Applications/Cursor.app/Contents/MacOS/Cursor")
        let waiting = try await fake.scanner(processes: [cursor]).scan("cursor-code-cache")
        #expect(waiting[names[0]]?.codes == [.appRunning])
        #expect(waiting.waitingBytes == result[names[0]]?.reclaimableBytes)
        #expect(result.waitingBytes == 0)
    }

    /// 时间相同的分不出先后，都留着
    @Test func sameTimeIsKeptTogether() {
        let times = [5, 9, 5, 1].map { Timestamp(timespec(tv_sec: $0, tv_nsec: 0)) }
        #expect(CandidateSelector.oldestKept(times, keeping: 2) == times[0])
        #expect(CandidateSelector.oldestKept([], keeping: 2) == nil)
    }
}

@Suite struct YourCallRuleTests {
    let fake: FakeHome
    init() throws { fake = try FakeHome() }

    @Test func webCachesExcludeOfflineData() async throws {
        let root = "Library/Application Support/Claude"
        for name in ["Cache.noindex", "GPUCache", "IndexedDB", "Service Worker", "Local Storage", "vm_bundles", "claude-code"] { try fake.file("\(root)/\(name)/x") }
        try fake.link("\(root)/Cache", to: "Cache.noindex")
        let result = try await fake.scanner().scan("claude-desktop-cache")
        #expect(result.names(.ready) == ["Cache.noindex", "GPUCache"])
        #expect(result.names(.blocked) == ["Cache"])
    }

    @Test(arguments: ["/Applications/Claude.app/Contents/MacOS/Claude", "/Applications/claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"])
    func runningAppBlocks(_ path: String) async throws {
        try fake.file("Library/Application Support/Claude/GPUCache/x")
        let app = RunningProcess(id: 3, path: path)
        #expect(try await fake.scanner(processes: [app]).scan("claude-desktop-cache")["GPUCache"]?.codes == [.appRunning])
    }

    @Test func accountCachesAreOneLevelDeeper() async throws {
        let root = "Library/Application Support/TDAppDesktop/users"
        for name in ["123/Cache", "123/Service Worker", "shared/Cache"] { try fake.file("\(root)/\(name)/x") }
        let result = try await fake.scanner().scan("tencent-docs-user-cache")
        #expect(result.items.map(\.name) == ["123/Cache"])
        #expect(result["123/Cache"]?.paths.map(\.description) == ["\(root)/123/Cache"])
    }

    @Test func updatePackageNeedsAppAndInstallerStopped() async throws {
        let root = "Library/Caches/com.microsoft.VSCode.ShipIt"
        try fake.file("\(root)/update.abc/Code.app/x")
        try fake.file("\(root)/ShipItState.plist")
        #expect(try await fake.scanner().scan("shipit-vscode").items.map(\.name) == ["update.abc"])
        #expect(try await fake.scanner().scan("shipit-vscode").names(.ready) == ["update.abc"])
        let installer = RunningProcess(id: 3, path: "/x/Squirrel.framework/Resources/ShipIt")
        #expect(try await fake.scanner(processes: [installer]).scan("shipit-vscode").names(.ready).isEmpty)
    }

    /// 没见过真实样本的更新目录，只认安装包，其他列为跳过
    @Test(arguments: [
        ("baidu-update", "Library/Application Support/Caches/baidunetdisk-updater/pending"),
        ("ynote-update", "Library/Application Support/Caches/ynote-desktop-updater/pending"),
        ("gemini-update", "Library/Caches/com.google.GeminiMacOS/Updates"),
    ]) func updateFoldersAcceptOnlyPackages(_ rule: String, root: String) async throws {
        for name in ["App-1.2.zip", "App.zi\u{200B}p", "update-info.json", "backup.db", "old/App.app/x", ".hidden.zip"] { try fake.file("\(root)/\(name)") }
        let result = try await fake.scanner().scan(rule)
        #expect(result.names(.ready) == ["App-1.2.zip"])
        #expect(result.names(.blocked) == ["App.zi\u{200B}p", "update-info.json", "backup.db", "old"])
        let installer = RunningProcess(id: 3, path: "/x/Squirrel.framework/Resources/ShipIt")
        #expect(try await fake.scanner(processes: [installer]).scan(rule).names(.ready).isEmpty)
    }

    @Test func oldAgyUsedByLauncherIsKept() async throws {
        for name in ["agy.123.old", "agy.124.old"] { try fake.program(".local/bin/" + name) }
        try fake.link(".local/bin/agy", to: "agy.123.old")
        let result = try await fake.scanner().scan("agy-old")
        #expect(result["agy.123.old"]?.codes == [.usedByLauncher])
        #expect(result["agy.124.old"]?.state == .ready)
    }

    @Test func oneUnreadableAccountDoesNotHideOthers() async throws {
        let root = "Library/Application Support/TDAppDesktop/users"
        for name in ["123/Cache", "456/Cache"] { try fake.file("\(root)/\(name)/x") }
        chmod(fake.path("\(root)/123"), 0)
        defer { chmod(fake.path("\(root)/123"), 0o700) }
        let result = try await fake.scanner().scan("tencent-docs-user-cache")
        #expect(result["123"]?.codes == [.unreadable])
        #expect(result["456/Cache"]?.state == .ready)
    }

    @Test func onlyOldAgyIsListed() async throws {
        for name in ["agy", "agy.old", "agy.123.old", "agy.notes", "other.old"] { try fake.program(".local/bin/" + name) }
        // 不能启动，说不清是什么
        try fake.file(".local/bin/agy.notes.old")
        let result = try await fake.scanner().scan("agy-old")
        #expect(result.names(.ready) == ["agy.123.old"])
        #expect(result.items.count == 2)
        #expect(result["agy.notes.old"]?.codes == [.unrecognizedName])
        #expect(!result.rule.tier.selectedByDefault)
    }
}

@Suite struct ViewOnlyRuleTests {
    @Test func neverBecomesCleanable() async throws {
        let fake = try FakeHome()
        for rule in RuleCatalog.all where rule.tier == .viewOnly {
            for child in ["vm_bundles", "projects", "system-images", "avd", "internal", "ImageCache", "hub", "update", "crx_cache", "pkgs"] {
                try fake.file("\(rule.root)/\(child)/x")
            }
        }
        let results = try await fake.scanner().scan(rules: RuleCatalog.all.filter { $0.tier == .viewOnly }).results
        #expect(results.allSatisfy { $0.items.count == 1 && $0.items[0].state == .reportOnly && $0.items[0].reasons.isEmpty })
    }

    /// 类型不对时没有统计，不能显示成 0
    @Test func unmeasuredIsNotZero() async throws {
        let fake = try FakeHome()
        try fake.file("elsewhere/x")
        try fake.link(".android/avd", to: "../elsewhere")
        let item = try #require(try await fake.scanner().scan("android-avd")["avd"])
        #expect(item.state == .blocked)
        #expect(item.codes == [.unexpectedKind])
        #expect(!item.isSizeComplete)
    }

    @Test func partialSizeIsMarked() async throws {
        let fake = try FakeHome()
        try fake.file(".android/avd/a")
        try fake.file(".android/avd/locked/b")
        chmod(fake.path(".android/avd/locked"), 0)
        defer { chmod(fake.path(".android/avd/locked"), 0o700) }
        let item = try #require(try await fake.scanner().scan("android-avd")["avd"])
        #expect(!item.isSizeComplete)
        #expect(item.codes == [.unreadable])
    }
}

/// 按格式放行的名称，任何位置多出一个组合符或看不见的字符，就不再是认得的名称
@Suite struct StrictNameTests {
    struct Sample: Sendable, CustomTestStringConvertible {
        let rule: String, root: String, name: String
        /// 名称后面还有的路径；为空时它本身就是文件
        var inside = ""
        /// 除了它还要有的东西，以及指向其中一个的启动入口
        var others: [String] = [], launched: String?
        var testDescription: String { rule + " " + name }
    }

    static let samples = [
        Sample(rule: "homebrew-downloads", root: "Library/Caches/Homebrew/downloads", name: String(repeating: "a", count: 64) + "--x-1.0.tar.gz"),
        Sample(rule: "npm-cacache", root: ".npm", name: "_cacache", inside: "/x"),
        Sample(rule: "pip-http", root: "Library/Caches/pip", name: "http-v2", inside: "/x"),
        Sample(rule: "node-gyp-headers", root: "Library/Caches/node-gyp", name: "22.1.0-beta.1", inside: "/x"),
        Sample(rule: "claude-cli-versions", root: ".local/share/claude/versions", name: "2.1.1", others: ["2.1.2", "2.1.3"], launched: "2.1.3"),
        Sample(rule: "cursor-agent-versions", root: ".local/share/cursor-agent/versions", name: "2026.10.01-aaa", inside: "/cursor-agent",
               others: ["2026.10.16-bbb/cursor-agent"], launched: "2026.10.16-bbb/cursor-agent"),
        Sample(rule: "cursor-agent-versions", root: ".local/share/cursor-agent/versions", name: ".2026.12.15-ddd", inside: "/notes.txt",
               others: ["2026.10.16-bbb/cursor-agent"], launched: "2026.10.16-bbb/cursor-agent"),
        Sample(rule: "grok-versions", root: ".grok/downloads", name: "grok-1.0.97-macos-aarch64",
               others: ["grok-1.0.100-macos-aarch64"], launched: "grok-1.0.100-macos-aarch64"),
        Sample(rule: "gradle-unused", root: ".gradle/caches", name: "8.11.1", inside: "/x", others: ["9.8.2/x"]),
        Sample(rule: "cursor-code-cache", root: "Library/Application Support/Cursor/CachedData", name: String(repeating: "a", count: 40), inside: "/x",
               others: [String(repeating: "b", count: 40) + "/x", String(repeating: "c", count: 40) + "/x"]),
        Sample(rule: "claude-desktop-cache", root: "Library/Application Support/Claude", name: "Code Cache", inside: "/x"),
        Sample(rule: "playwright-browsers", root: "Library/Caches/ms-playwright", name: "chromium-1187", inside: "/x"),
        Sample(rule: "npx-cache", root: ".npm/_npx", name: "0123456789abcdef", inside: "/x"),
        Sample(rule: "shipit-vscode", root: "Library/Caches/com.microsoft.VSCode.ShipIt", name: "update.abc", inside: "/x"),
        Sample(rule: "agy-old", root: ".local/bin", name: "agy.123.old"),
    ]

    @Test(arguments: samples) func extraCharacterIsNotAccepted(_ sample: Sample) async throws {
        let fake = try FakeHome()
        try fake.program("\(sample.root)/\(sample.name)\(sample.inside)")
        // 编译缓存按时间排先后，要和样本隔开
        try await Task.sleep(for: .milliseconds(20))
        for other in sample.others { try fake.program("\(sample.root)/\(other)") }
        if let launched = sample.launched { try fake.link(".local/bin/tool", to: fake.path("\(sample.root)/\(launched)")) }
        try fake.text("Work/a/gradle/wrapper/gradle-wrapper.properties", "distributionUrl=https\\://services.gradle.org/distributions/gradle-9.8.2-all.zip\n")
        let before = try await fake.scanner().scan(sample.rule)
        try #require(before.names(.ready) == [sample.name])

        let scalars = Array(sample.name.unicodeScalars)
        // 组合符、零宽连接符、变体选择符、零宽空格，以及会和后一个字符合并的前置符号
        for extra in ["\u{301}", "\u{200D}", "\u{FE0F}", "\u{200B}", "\u{600}"] as [Unicode.Scalar] {
            for index in 0...scalars.count {
                let name = String(String.UnicodeScalarView(scalars[..<index] + [extra] + scalars[index...]))
                try fake.program("\(sample.root)/\(name)\(sample.inside)")
            }
        }
        let after = try await fake.scanner().scan(sample.rule)
        #expect(after.names(.ready) == [sample.name])
        #expect(after[sample.name]?.paths == before[sample.name]?.paths)
    }
}
