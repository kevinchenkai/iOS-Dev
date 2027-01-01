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

    @Test func everyProjectCounts() async throws {
        try project("a", "9.8.2")
        try project("deep/b/c/d", "8.11.1")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready).isEmpty)
    }

    @Test func unknownUsageBlocksRule() async throws {
        #expect(try await fake.scanner().scan("gradle-unused").reasons.map(\.code) == [.currentVersionUnknown])
        try project("a", "9.8.2")
        #expect(try await fake.scanner().scan("gradle-unused").names(.ready) == ["8.11.1"])
        // 有一个项目看不懂，就不能断定旧版本没人用
        try fake.text("Work/b/gradle/wrapper/gradle-wrapper.properties", "distributionUrl=https\\://example.com/custom.zip")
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
        for name in ["grok-1.0.97-macos-aarch64", "grok-1.0.100-macos-aarch64", "grok-macos-aarch64"] { try fake.file(".grok/downloads/" + name) }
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

    @Test func onlyOldAgyIsListed() async throws {
        for name in ["agy", "agy.123.old", "agy.notes", "other.old"] { try fake.file(".local/bin/" + name) }
        let result = try await fake.scanner().scan("agy-old")
        #expect(result.items.map(\.name) == ["agy.123.old"])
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
