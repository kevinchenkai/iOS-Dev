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
        try fake.link("c/link", to: "a")

        let manifest = try fake.inspect("c")
        #expect(manifest.allocatedBytes == (try du("c")))
        #expect(manifest.allocatedBytes < 1 << 20)
        #expect(manifest.reclaimableBytes == manifest.allocatedBytes)
        #expect(manifest.fileCount == 7)
        #expect(manifest.issues.isEmpty)
    }

    /// 一个候选项的两个处理对象之间有硬链接：占用只算一次，两处都删才释放
    @Test func hardLinkAcrossTargetsIsCountedOnce() throws {
        try fake.file("a/x", bytes: 80_000)
        try fake.directory("b")
        #expect(Darwin.link(fake.path("a/x"), fake.path("b/x")) == 0)
        var links = TreeInspector.HardLinks()
        let inspector = TreeInspector(home: fake.home, policy: PathPolicy(), userID: getuid())
        let manifests = try ["a", "b"].map { try inspector.inspect(RelativePath($0), expecting: .directory, links: &links) }
        #expect(manifests.map(\.allocatedBytes) == [81_920, 0])
        #expect(manifests.map(\.reclaimableBytes) == [0, 81_920])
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
        #expect(manifest.issues == [BlockReason(.linkLeavesItem, "out")])
    }

    @Test(arguments: [
        ("Versions/A", true), ("./Versions/A", true), ("..", true),
        ("../..", false), ("../../c-other", false), ("/usr", false),
        // 名称后面的 .. 说不清会走到哪里
        ("Versions/../Versions/A", false), ("up/../../outside", false),
        // 先退到外面再按名字走回来，也不能证明走回的是同一个目录
        ("../../c/F.framework/Versions/A", false), ("../../c\u{200B}/x", false),
        // 组合符会和前面的斜杠并成一个字符，按字符拆分就数不清退了几层
        ("../../\u{301}outside", false), ("/\u{301}outside", false), ("Versions/\u{301}/../../../../x", false), ("../\u{301}x", true),
    ]) func linksMayOnlyStayInside(_ target: String, allowed: Bool) throws {
        try fake.file("c/F.framework/Versions/A/F")
        try fake.link("c/F.framework/Current", to: target)
        #expect(try fake.inspect("c").issues.map(\.code) == (allowed ? [] : [.linkLeavesItem]))
    }

    @Test func absoluteLinkInsideIsAllowed() throws {
        try fake.file("c/a")
        try fake.link("c/abs", to: fake.path("c/a"))
        #expect(try fake.inspect("c").issues.isEmpty)
        // 放行要求写法完全一致
        try fake.link("c/other", to: fake.path("c\u{200B}/a"))
        #expect(try fake.inspect("c").issues == [BlockReason(.linkLeavesItem, "other")])
    }

    /// 读完元数据、打开之前被换掉
    @Test func replacedDirectoryIsNotEntered() throws {
        try fake.file("c/a")
        let node = try fake.home.handle.metadata("c")
        _ = try fake.home.handle.openChild("c", expecting: node)
        try FileManager.default.moveItem(atPath: fake.path("c"), toPath: fake.path("old"))
        try fake.file("c/a")
        #expect(throws: FileSystemError.changed(fake.home.path + "/c")) { try fake.home.handle.openChild("c", expecting: node) }
    }

    @Test func changeDuringListingIsNoticed() throws {
        try fake.file("c/a")
        let handle = try fake.home.handle.openChild("c")
        try handle.verifyUnchanged()
        try fake.file("c/b")
        #expect(throws: FileSystemError.changed(fake.home.path + "/c")) { try handle.verifyUnchanged() }
    }

    /// 目录记录长度不一，名称最长 255 字节
    @Test func listsNamesOfAnyLength() throws {
        try fake.directory("c")
        let names = (0..<2000).map { index in String(repeating: "x", count: index % 251) + String(format: "%04d", index) }
        for name in names { close(open(fake.path("c/" + name), O_CREAT | O_WRONLY, 0o600)) }
        #expect(try fake.home.handle.openChild("c").entryNames() == names.sorted())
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
        // 发现后不再往里读
        #expect(try !fake.inspect("dir").entries.contains { $0.path.hasSuffix("config") })
    }

    /// `.git` 连元数据都不读：不管是什么类型、在不在，都在访问之前就拒绝
    @Test(arguments: ["file", "directory", "link", "missing"], [".git", ".GIT", ".gi\u{200B}t"]) func gitIsNeverTouched(_ kind: String, name: String) throws {
        try fake.file("dir/a")
        switch kind {
        case "file": try fake.file("dir/\(name)", bytes: 1367)
        case "directory": try fake.file("dir/\(name)/HEAD")
        case "link": try fake.link("dir/\(name)", to: "a")
        default: break
        }
        let handle = try fake.home.handle.openChild("dir")
        let refused = FileSystemError.offLimits(handle.path + "/" + name)
        #expect(throws: refused) { try handle.metadata(name) }
        #expect(throws: refused) { try handle.openChild(name) }
        #expect(throws: refused) { try handle.readLink(name) }
        #expect(throws: refused) { try handle.readFile(name) }
        #expect(throws: refused) { try handle.program(name) }
        #expect(throws: FileSystemError.self) { try DirectoryHandle.open(absolutePath: handle.path + "/" + name) }
        #expect(LinkTrace(path: handle.path + "/" + name, home: fake.home).end == .unknown)

        // 清单里也没有它的大小和其他信息
        let manifest = try fake.inspect("dir")
        #expect(manifest.entries.map(\.path) == ["", "a"])
        #expect(manifest.issues == (kind == "missing" ? [] : [BlockReason(.protectedInside, name)]))
        #expect(manifest.isComplete == (kind == "missing"))
    }

    @Test func unreadableSubtreeIsReportedNotZero() throws {
        try fake.file("c/secret/file")
        chmod(fake.path("c/secret"), 0)
        defer { chmod(fake.path("c/secret"), 0o700) }
        let manifest = try fake.inspect("c")
        #expect(manifest.issues == [BlockReason(.unreadable, "secret")])
        #expect(!manifest.isComplete)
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
