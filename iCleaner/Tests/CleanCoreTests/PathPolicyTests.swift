import Foundation
import Testing
@testable import CleanCore

@Suite struct PathPolicyTests {
    @Test(arguments: ["", "/", "/etc", "a//b", "a/", ".", "..", "a/../b", "a/./b", "a\0b"])
    func rejectsUnsafePaths(_ path: String) {
        #expect(throws: PathError.self) { try RelativePath(path) }
    }

    @Test(arguments: [
        "Work", "Work/iOS-Dev/iCleaner", "Documents/a", ".ssh/id_rsa", ".Trash/x",
        "Library/Keychains/login.keychain-db", "Library/Mobile Documents/com~apple~CloudDocs",
        "Library/Preferences/a.plist", "Library/Containers/com.foo", "Library/Application Support/iCleaner/logs",
        // 大小写、零宽字符变体
        "work/x", "LIBRARY/keychains/x", "library/mobile documents", "Li\u{200D}brary/Keychains",
        // 禁区的上级：处理它会连带影响禁区
        "Library", "Library/Application Support",
        // 任意位置的 .git
        "foo/.git", "foo/.GIT/config", "foo/.g\u{200C}it", ".git",
    ])
    func forbids(_ path: String) throws {
        #expect(PathPolicy().denial(for: try RelativePath(path))?.code == .forbiddenPath)
    }

    @Test(arguments: [
        ("Library/Caches/com.tencent.xinWeChat/x", "微信"),
        ("library/caches/COM.TENCENT.XINWECHAT", "微信"),
        ("Library/Caches/5A4RE8SF68.com.tencent.xinWeChat", "微信"),
        ("Library/Application Support/5A4RE8SF68.com.tencent.xinWeChat.x", "微信"),
        ("Library/Caches/Microsoft Edge", "Edge"),
        ("Library/Application Support/Google/Chrome/component_crx_cache", "Chrome"),
        ("Library/Application Support/Google", "Chrome"),
        ("Library/Caches/com.openai.codex", "Codex"),
        (".codex/sessions", "Codex"),
        ("Library/Caches/com.google.antigravity.ShipIt", "antigravity"),
        (".gemini/tmp", "antigravity"),
        // 固定部分后面紧跟组合符，也算保留名单里的
        ("Library/Caches/com.google.Chrome\u{301}x", "Chrome"), ("Library/Caches/com.microsoft.edgemac\u{301}", "Edge"),
        ("Library/Caches/5A4RE8SF68.com.tencent.xinWeChat\u{301}", "微信"), (".antigravity\u{308}", "antigravity"),
    ])
    func keepsListedApps(_ path: String, app: String) throws {
        #expect(PathPolicy().denial(for: try RelativePath(path)) == BlockReason(.keptApp, app))
    }

    @Test(arguments: ["Library/Caches/Homebrew", ".npm/_cacache", "Workshop", "Library/Caches/Googlex/Chrome", "foo/.github", "foo/.gitignore"])
    func allowsUnrelatedPaths(_ path: String) throws {
        #expect(PathPolicy().denial(for: try RelativePath(path)) == nil)
    }

    @Test func unicodeFormsAreEquivalent() throws {
        let policy = PathPolicy(userKept: [try RelativePath("Library/Caches/caf\u{E9}")])
        #expect(policy.denial(for: try RelativePath("Library/Caches/CAFE\u{301}/x"))?.code == .userKept)
    }

    @Test func userKeptPathIsLiteral() throws {
        let policy = PathPolicy(userKept: [try RelativePath("Library/Caches/*")])
        #expect(policy.denial(for: try RelativePath("Library/Caches/foo")) == nil)
    }

    @Test func executableRulesHavePreciseRoots() {
        for rule in RuleCatalog.all where rule.tier != .viewOnly {
            #expect(PathPolicy().denial(for: rule.root) == nil, "\(rule.id)")
            #expect(!["Library/Caches", ".local/share", ".cache"].contains(rule.root.description))
            // 共用目录里只认一种文件名
            if rule.root.description == ".local/bin" { #expect(rule.id == "agy-old") }
        }
        #expect(Set(RuleCatalog.all.map(\.id)).count == RuleCatalog.all.count)
    }

    @Test func tierDecidesActionAndDefault() {
        #expect(CleanTier.allCases.map(\.action) == [.delete, .trash, .trash, .reportOnly])
        #expect(CleanTier.allCases.map(\.selectedByDefault) == [true, true, false, false])
        // 只有这 4 条规则会直接删除，增减都要先改方案
        #expect(RuleCatalog.all.filter { $0.action == .delete }.map(\.id) == ["homebrew-downloads", "npm-cacache", "pip-http", "node-gyp-headers"])
    }

    /// 路过上级目录可以，禁区本身和里面不行；保留名单只是不清，可以看元数据
    @Test(arguments: [
        ("Library", false), ("Library/Keychains", true), ("library/keychains/x", true), (".ssh/pin", true), ("Work", true),
        (".local/share/.git", true), (".local/share/.gi\u{200B}t", true), (".codex/bin/x", false), (".sshx", false),
    ]) func offLimits(_ path: String, expected: Bool) {
        #expect(PathPolicy.isOffLimits(inHome: path.split(separator: "/").map(String.init)) == expected)
    }

    /// 主目录之外只有几处能读，其他地方碰都不碰。写法不完全一致也不行
    @Test(arguments: [
        ("/usr/local/bin/x", true), ("/opt", true), ("/opt/homebrew/Cellar/x", true), ("/Applications/A.app", true), ("/System/Library/x", true),
        ("/Volumes/Disk/x", false), ("/opt/other", false), ("/Users/Shared/x", false), ("/private/tmp/x", false), ("/System/Volumes/Data/x", false),
        ("/Applications\u{200B}/x", false), ("/usr/local/.git", false),
    ]) func readableOutsideHome(_ path: String, expected: Bool) throws {
        let fake = try FakeHome()
        #expect(PathPolicy.isReadable(outsideHome: path.split(separator: "/").map(String.init), home: fake.home) == expected)
    }

    @Test func pathToHomeIsReadable() throws {
        let fake = try FakeHome()
        let home = fake.home.path.split(separator: "/").map(String.init)
        for count in 1...home.count { #expect(PathPolicy.isReadable(outsideHome: Array(home.prefix(count)), home: fake.home)) }
        #expect(!PathPolicy.isReadable(outsideHome: home.dropLast() + ["outside"], home: fake.home))
    }

    /// 每条规则的位置都不能在禁区里
    @Test func noRuleIsOffLimits() {
        #expect(RuleCatalog.all.allSatisfy { !PathPolicy.isOffLimits(inHome: $0.root.components) })
    }

    /// 系统只认斜杠这个字节，后面跟着组合符也一样
    @Test func pathsAreSplitByByte() throws {
        #expect(pathComponents("/a/\u{301}b//c") == ["a", "\u{301}b", "c"])
        #expect(pathComponents("a/\u{301}b//c", omittingEmpty: false) == ["a", "\u{301}b", "", "c"])
        #expect(isAbsolutePath("/\u{301}a") && !isAbsolutePath("a/") && !isAbsolutePath(""))
        #expect(try RelativePath("a/\u{301}b").components.count == 2)
        #expect(throws: PathError.self) { try RelativePath(["a/\u{301}b"]) }
        #expect(throws: PathError.self) { try RelativePath(["a\0\u{301}b"]) }
        #expect(isHidden(".\u{301}a"))
        #expect(RunningProcess(id: 1, path: "/Applications/Cursor.app/\u{301}x/y").belongs(toApp: "Cursor.app"))
    }

    /// 去掉固定的开头时只去掉那几个字节，不会带走后面的组合符
    @Test(arguments: [
        ("update.abc", "update.", "", "abc"), ("agy.1.old", "agy.", ".old", "1"), ("agy..old", "agy.", ".old", ""), (".a", ".", "", "a"),
        ("agy.old", "agy.", ".old", nil), ("Update.abc", "update.", "", nil), ("", ".", "", nil),
        (".\u{301}a", ".", "", nil), ("update.a\u{301}", "update.", "", nil), ("agy.1\u{200D}.old", "agy.", ".old", nil),
    ] as [(String, String, String, String?)]) func fixedPartsAreRemovedByByte(_ name: String, prefix: String, suffix: String, expected: String?) {
        #expect(middle(of: name, prefix: prefix, suffix: suffix) == expected)
    }

    @Test func nameWithSlashInsideIsRejected() throws {
        let fake = try FakeHome()
        try fake.file("a/\u{301}b")
        #expect(throws: PathError.self) { try fake.home.handle.metadata("a/\u{301}b") }
        #expect(throws: FileSystemError.self) { try DirectoryHandle.open(absolutePath: fake.path("a/.git/\u{301}b")) }
    }
}
