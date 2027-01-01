import Foundation
import Testing
@testable import CleanCore

@Suite struct VersionTests {
    @Test func comparesNumerically() throws {
        let ascending = ["2.1.99", "2.1.100-alpha", "2.1.100-beta.2", "2.1.100-beta.10", "2.1.100-rc.1", "2.1.100-rc2", "2.1.100-rc10", "2.1.100", "2.9.0", "2.10.0"]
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
        for bad in ["modules-2", "jars-9", "8", "8.11-rc-1", "8.1.1.1", "8.011"] { #expect(ToolVersion.gradle(bad) == nil) }
    }

    private static let official = "distributionUrl=https\\://services.gradle.org/distributions/gradle-9.8.2-all.zip"

    @Test(arguments: [official, "a=b\n# 中文注释\n  ! x\n" + official + "\n", "distributionUrlOther=x\n" + official, "distributionUrl : https://x/gradle-9.8.2-bin.zip"])
    func readsWrapperVersion(_ properties: String) {
        #expect(GradleProjects.version(in: properties) == ToolVersion.gradle("9.8.2"))
    }

    /// 看不懂就要说看不懂，不能猜
    @Test(arguments: [
        "", "a=b", "distributionUrl=", "distributionUrl=https\\://x/custom.zip", "distributionUrl=https\\://x/gradle-custom-bin.zip",
        "distributionUrl=https\\://x/gradle-8.11-rc-1-bin.zip", "distributionUrl=https\\://x/gradle-8.11.1.0-all.zip",
        "distributionUrl=https\\://x/gradle-8.11-src.zip", official + "\n" + official, "a=b\\\n" + official, official + "\\\n/x",
        // 转义的键也是 distributionUrl，而且写在后面的生效
        official + "\ndistribution\\u0055rl=https\\://x/gradle-8.11-bin.zip",
        "distributionUrl=https\\://x/gradle-8.11-bin.zip?ref=/gradle-9.1.0-all.zip", "distributionUrl=https\\://x/gradle-8.11-bin.zip#/gradle-9.1.0-all.zip",
        "distributionUrl=https\\://x/gradle-8.11\\u002e1-bin.zip", "distributionUrl=gradle-8.11-bin.zip", "distributionUrl=https\\://x/gradle--8.11--bin.zip",
        // 组合符会和前面的符号并成一个字符
        "distributionUrl=https\\://x/gradle-8.11-bin.zip?\u{301}/gradle-9.8.2-all.zip", official + "\ndistributionUrl=\u{301}https\\://x/gradle-8.11-bin.zip",
        official + "\u{C}distributionUrl=https\\://x/gradle-8.11-bin.zip",
    ])
    func rejectsUnclearWrapper(_ properties: String) {
        #expect(GradleProjects.version(in: properties) == nil)
    }

    @Test(arguments: ["", "2.1", "2.1.x", "v2.1.3", "2.1.3.4", "2.1.-3", "2.1.3-", "2.1.3-a b", "latest", "99999999999999999999.1.1",
        // 前导零和随意的后缀都不是工具自己的写法，可能是用户留的
        "2.01.3", "02.1.3", "2.1.3-backup", "2.1.3-copy.1", "2.1.3-beta.x", "２.1.3", "2.1.3-beta.01", "2.1.3-rc02", "2.1.3-beta.1.00"])
    func rejectsBadSemantic(_ name: String) { #expect(ToolVersion.semantic(name) == nil) }

    @Test(arguments: ["2026.10.16", "2026.10.16-", "2026.10.16-xyz", "1.2.3-abc", ".2026.10.16-abc", "2026.10.16-abc-def", "2026.99.99-dead", "2026.02.29-abc", "2026.1.5-abc", "2026.10.16--abc",
        // 总长度对，但各段宽度不对
        "2026.1.005-dead", "02026.1.05-dead", "2026.001.5-dead", "2026.10.16-ａｂｃ"])
    func rejectsBadDated(_ name: String) { #expect(ToolVersion.dated(name) == nil) }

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
