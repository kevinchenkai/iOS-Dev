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
        ("Library/Caches/Microsoft Edge", "Edge"),
        ("Library/Application Support/Google/Chrome/component_crx_cache", "Chrome"),
        ("Library/Application Support/Google", "Chrome"),
        ("Library/Caches/com.openai.codex", "Codex"),
        (".codex/sessions", "Codex"),
        ("Library/Caches/com.google.antigravity.ShipIt", "antigravity"),
        (".gemini/tmp", "antigravity"),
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
        for rule in RuleCatalog.executable {
            #expect(PathPolicy().denial(for: rule.root) == nil, "\(rule.id)")
            #expect(rule.action != .reportOnly)
            #expect(!["Library/Caches", ".local/bin", ".local/share", ".cache"].contains(rule.root.description))
        }
        #expect(RuleCatalog.reportOnly.allSatisfy { $0.action == .reportOnly && !$0.selectedByDefault })
        #expect(Set(RuleCatalog.all.map(\.id)).count == RuleCatalog.all.count)
    }
}
