import Foundation
import Testing
@testable import CleanCore

@Suite struct VersionTests {
    @Test func comparesNumerically() throws {
        let ascending = ["2.1.99", "2.1.100-alpha", "2.1.100-beta.2", "2.1.100-beta.10", "2.1.100-beta.x", "2.1.100", "2.9.0", "2.10.0"]
        let versions = try ascending.map { try #require(ToolVersion.semantic($0)) }
        for (a, b) in zip(versions, versions.dropFirst()) {
            #expect(a.compare(b) == .orderedAscending)
            #expect(b.compare(a) == .orderedDescending)
        }
        #expect(versions[0].compare(versions[0]) == .orderedSame)
    }

    @Test func commitHashHasNoOrder() throws {
        let a = try #require(ToolVersion.dated("2026.10.16-fff")), b = try #require(ToolVersion.dated("2026.10.16-000"))
        #expect(a.compare(b) == .orderedSame)
    }

    @Test func gradleVersions() throws {
        #expect(try #require(ToolVersion.gradle("8.11")).compare(try #require(ToolVersion.gradle("8.11.0"))) == .orderedSame)
        for bad in ["modules-2", "jars-9", "8", "8.11-rc-1", "8.1.1.1"] { #expect(ToolVersion.gradle(bad) == nil) }
        #expect(GradleProjects.version(in: "a=b\ndistributionUrl=https\\://services.gradle.org/distributions/gradle-9.8.2-all.zip\n") == "9.8.2")
        #expect(GradleProjects.version(in: "distributionUrl=https\\://example.com/custom.zip") == nil)
        #expect(GradleProjects.version(in: "") == nil)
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
        ("bundles/2.1.3@abc", nil),
        ("bundles/2.1.4@abc/x", nil),
        ("bundles/2.1.30@abc/x", nil),
        ("/abs/bundles/2.1.3@abc", nil),
        ("../bundles/2.1.3@abc", nil),
        ("bundles/2.1.3@abc/../../..", nil),
        ("other/2.1.3@abc", nil),
    ] as [(String, String?)])
    func parsesClaudeLinks(_ target: String, expected: String?) {
        #expect((try? RelativePath(target)).flatMap { CandidateSelector.bundleName(linkTarget: $0, version: "2.1.3") } == expected)
    }
}
