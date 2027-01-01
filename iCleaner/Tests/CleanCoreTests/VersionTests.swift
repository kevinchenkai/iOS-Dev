import Foundation
import Testing
@testable import CleanCore

@Suite struct VersionTests {
    @Test func comparesNumerically() throws {
        let names = ["2.1.99", "2.1.100", "2.10.0", "2.9.0", "2.1.100-beta.1"]
        let sorted = try names.map { try #require(ToolVersion.semantic($0)) }.sorted()
        #expect(sorted.map { $0.numbers.map(String.init).joined(separator: ".") + ($0.suffix.isEmpty ? "" : "-" + $0.suffix) }
            == ["2.1.99", "2.1.100-beta.1", "2.1.100", "2.9.0", "2.10.0"])
    }

    @Test(arguments: ["", "2.1", "2.1.x", "v2.1.3", "2.1.3.4", "2.1.-3", "2.1.3-", "2.1.3-a b", "latest", "99999999999999999999.1.1"])
    func rejectsBadSemantic(_ name: String) { #expect(ToolVersion.semantic(name) == nil) }

    @Test(arguments: ["2026.10.16", "2026.10.16-", "2026.10.16-xyz", "1.2.3-abc", ".2026.10.16-abc", "2026.10.16-abc-def"])
    func rejectsBadDated(_ name: String) { #expect(ToolVersion.dated(name) == nil) }

    @Test(arguments: [
        ("/h/.local/share/x/1", ".local/share/x/1"),
        ("../share/x/1", ".local/share/x/1"),
        ("./../share/./x", ".local/share/x"),
        ("/H/.local/share/x", ".local/share/x"),
        ("/etc/passwd", nil),
        ("/h", nil),
        ("/h2/x", nil),
        ("../../../etc", nil),
    ] as [(String, String?)])
    func resolvesLauncherTargets(_ target: String, expected: String?) {
        #expect(LauncherIndex.resolve(target, from: "/h/.local/bin", home: "/h")?.description == expected)
    }

    @Test(arguments: [
        ("bundles/2.1.3@abc/claude.app/Contents/MacOS/claude", "2.1.3@abc"),
        ("bundles/2.1.3@abc", "2.1.3@abc"),
        ("bundles/2.1.4@abc/x", nil),
        ("bundles/2.1.30@abc/x", nil),
        ("/abs/bundles/2.1.3@abc", nil),
        ("../bundles/2.1.3@abc", nil),
        ("bundles/2.1.3@abc/../../..", nil),
        ("other/2.1.3@abc", nil),
    ] as [(String, String?)])
    func parsesClaudeLinks(_ target: String, expected: String?) {
        #expect(CandidateSelector.bundleName(linkTarget: target, version: "2.1.3") == expected)
    }
}
