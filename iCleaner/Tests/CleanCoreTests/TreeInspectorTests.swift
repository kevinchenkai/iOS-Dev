import Darwin
import Foundation
import Testing
@testable import CleanCore

@Suite struct TreeInspectorTests {
    let fake: FakeHome
    init() throws { fake = try FakeHome() }

    private func du(_ relative: String) throws -> Int64 {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/du")
        process.arguments = ["-sk", fake.path(relative)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Int64(output.prefix { $0.isNumber })! * 1024
    }

    // MARK: 大小

    @Test func matchesDuIncludingPackagesSparseFilesAndHardLinks() throws {
        try fake.file("c/a", bytes: 10_000)
        try fake.file("c/.hidden/b", bytes: 5)
        try fake.file("c/Some.app/Contents/MacOS/bin", bytes: 300_000)
        try fake.file("c/hard1", bytes: 50_000)
        #expect(Darwin.link(fake.path("c/hard1"), fake.path("c/hard2")) == 0)
        try fake.file("c/sparse", bytes: 1)
        #expect(Darwin.truncate(fake.path("c/sparse"), 100 << 20) == 0)
        try fake.link("c/link", to: "/usr")

        let manifest = try fake.inspect("c")
        #expect(manifest.allocatedBytes == (try du("c")))
        #expect(manifest.allocatedBytes < 1 << 20)
        #expect(manifest.reclaimableBytes == manifest.allocatedBytes)
        #expect(manifest.fileCount == 7)
        #expect(manifest.issues.isEmpty)
    }

    @Test func hardLinkOutsideIsNotReclaimable() throws {
        try fake.file("keep/original", bytes: 80_000)
        try fake.file("c/own", bytes: 4096)
        #expect(Darwin.link(fake.path("keep/original"), fake.path("c/linked")) == 0)
        let manifest = try fake.inspect("c")
        #expect(manifest.allocatedBytes == (try du("c")))
        #expect(manifest.reclaimableBytes == 4096)
    }

    @Test func clonesCountOnlyPrivateBlocks() throws {
        try fake.file("keep/original", bytes: 1 << 20)
        try fake.directory("c")
        #expect(clonefile(fake.path("keep/original"), fake.path("c/clone"), 0) == 0)
        let manifest = try fake.inspect("c")
        #expect(manifest.allocatedBytes == 1 << 20)
        #expect(manifest.reclaimableBytes == 0)
    }

    // MARK: 链接

    @Test func doesNotFollowLinksInside() throws {
        try FileManager.default.createDirectory(at: fake.outside, withIntermediateDirectories: true)
        try Data(count: 1 << 20).write(to: fake.outside.appending(path: "sentinel"))
        try fake.file("c/a")
        try fake.link("c/out", to: fake.outside.path)
        let manifest = try fake.inspect("c")
        #expect(manifest.allocatedBytes == 4096)
        #expect(Set(manifest.entries.map(\.path)) == ["", "a", "out"])
    }

    @Test func rejectsLinkAtEveryLevel() throws {
        try fake.file("real/b/c/file")
        try fake.link("a", to: fake.path("real"))
        try fake.link("real/b2", to: "b")
        #expect(rejection { _ = try fake.inspect("a/b/c") } == .symlinkInPath)
        #expect(rejection { _ = try fake.inspect("real/b2/c") } == .symlinkInPath)
        #expect(rejection { _ = try fake.inspect("real/b2") } == .unexpectedKind)
    }

    @Test func linkItselfIsInspectedWithoutFollowing() throws {
        try fake.file("real/file", bytes: 50_000)
        try fake.link("l", to: "real")
        let manifest = try fake.inspect("l", expecting: .symlink)
        #expect(manifest.entries.count == 1)
        #expect(manifest.allocatedBytes == 0)
    }

    // MARK: 整棵子树

    @Test(arguments: [".git", ".GIT"]) func findsNestedGit(_ name: String) throws {
        try fake.file("dir/x/y/\(name)/config")
        #expect(try fake.inspect("dir").issues.map(\.code) == [.protectedInside])
        try fake.file("worktree/x/\(name)")
        #expect(try fake.inspect("worktree").issues.map(\.code) == [.protectedInside])
    }

    @Test func unreadableSubtreeIsReportedNotZero() throws {
        try fake.file("c/secret/file")
        chmod(fake.path("c/secret"), 0)
        defer { chmod(fake.path("c/secret"), 0o700) }
        #expect(try fake.inspect("c").issues == [BlockReason(.unreadable, "secret")])
    }

    @Test func flagsLockedForeignAndSpecialFiles() throws {
        try fake.file("locked/file")
        chflags(fake.path("locked/file"), UInt32(UF_IMMUTABLE))
        defer { chflags(fake.path("locked/file"), 0) }
        #expect(try fake.inspect("locked").issues.map(\.code) == [.locked])

        try fake.directory("special")
        #expect(mkfifo(fake.path("special/pipe"), 0o600) == 0)
        #expect(try fake.inspect("special").issues.map(\.code) == [.unknownType])

        try fake.file("foreign/file")
        #expect(try fake.inspect("foreign", userID: getuid() + 1).issues.map(\.code) == [.notOwned])
    }

    /// 占位文件只有系统能创建，这里验证标志位的识别
    @Test func recognizesCloudPlaceholderFlag() {
        var st = stat()
        st.st_mode = S_IFREG
        #expect(!FileNode(st).isCloudPlaceholder)
        st.st_flags = UInt32(SF_DATALESS)
        #expect(FileNode(st).isCloudPlaceholder)
        #expect(CloudFiles.disableAutomaticDownload())
    }

    @Test func refusesOtherVolumes() throws {
        let root = try DirectoryHandle.open(absolutePath: "/")
        #expect(throws: FileSystemError.crossesVolume("//dev")) { try root.openChild("dev") }
    }

    @Test func policyIsCheckedFirst() throws {
        try fake.file("Work/a")
        try fake.file("Library/Caches/com.google.antigravity/a")
        #expect(rejection { _ = try fake.inspect("Work") } == .forbiddenPath)
        #expect(rejection { _ = try fake.inspect("Library/Caches/com.google.antigravity") } == .keptApp)
    }
}
