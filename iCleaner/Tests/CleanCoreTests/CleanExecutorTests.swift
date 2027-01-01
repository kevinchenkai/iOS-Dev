import Darwin
import Foundation
import Testing
@testable import CleanCore

/// 清理执行。全部在临时目录的假数据上进行，废纸篓也是假主目录里的。
@Suite struct CleanExecutorTests {
    static let versions = ".local/share/claude/versions"
    let fake: FakeHome

    init() throws {
        fake = try FakeHome()
        try fake.directory(".Trash")
        try fake.directory("Library/Application Support")
        // 外面的哨兵，任何时候都不能变
        try FileManager.default.createDirectory(at: fake.outside.appending(path: "_cacache/a"), withIntermediateDirectories: true)
        try Data("sentinel".utf8).write(to: fake.outside.appending(path: "_cacache/a/b"))
    }

    // MARK: 准备

    private func npmCache() throws {
        try fake.file(".npm/_cacache/a/b")
        try fake.file(".npm/_cacache/a/c")
        try fake.file(".npm/_cacache/z")
        try fake.file(".npm/_logs/keep")
    }

    /// 三个版本，启动 2.1.3，可清理的是 2.1.1：版本链接和它的实体
    private func claudeVersions() throws {
        for version in ["2.1.1", "2.1.2", "2.1.3"] {
            try fake.program("\(Self.versions)/bundles/\(version)@abc/bin/claude")
            try fake.link("\(Self.versions)/\(version)", to: "bundles/\(version)@abc/bin/claude")
        }
        try fake.link(".local/bin/claude", to: fake.path("\(Self.versions)/2.1.3"))
    }

    private func executor(
        processes: [RunningProcess] = [], onStep: @escaping @Sendable (CleanExecutor.Step) -> Void = { _ in }
    ) -> CleanExecutor {
        var executor = CleanExecutor(environment: fake.environment(processes: processes))
        executor.onStep = onStep
        return executor
    }

    private func ready(_ rules: String...) async throws -> [ScanItem] {
        try await fake.scanner().scan().readyItems.filter { rules.contains($0.ruleID) }
    }

    private func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(fake.path(path), &st) == 0
    }

    private func trashNames() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: fake.path(".Trash"))) }

    private func sentinelIsIntact() -> Bool { (try? Data(contentsOf: fake.outside.appending(path: "_cacache/a/b"))) == Data("sentinel".utf8) }

    /// 只在某一步第一次出现时执行
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func callAsFunction(_ body: () throws -> Void) {
            lock.withLock {
                guard !done else { return }
                done = true
                do { try body() } catch { Issue.record(error) }
            }
        }
    }

    // MARK: 正常流程

    @Test func rehearsalIsDefaultAndChangesNothing() async throws {
        try npmCache()
        try claudeVersions()
        let items = try await ready("npm-cacache", "claude-cli-versions")
        let before = fake.contents()
        let report = try await executor().run(items)
        #expect(report.isRehearsal)
        #expect(report.items.map(\.outcome) == [.wouldClean, .wouldClean])
        #expect(fake.contents() == before)
        #expect(!exists("Library/Application Support/iCleaner"))
    }

    @Test func deletesExactlyTheCache() async throws {
        try npmCache()
        // 里面的链接、硬链接都只删条目本身
        try fake.link(".npm/_cacache/link", to: "a/b")
        #expect(link(fake.path(".npm/_cacache/a/b"), fake.path(".npm/_cacache/b2")) == 0)
        #expect(link(fake.path(".npm/_cacache/a/c"), fake.path("kept-elsewhere")) == 0)
        let report = try await executor().run(try await ready("npm-cacache"), mode: .real)
        #expect(report.items.map(\.outcome) == [.deleted])
        #expect(report.items[0].removedFiles == 5)
        #expect(!exists(".npm/_cacache"))
        #expect(exists(".npm/_logs/keep") && exists("kept-elsewhere"))
        #expect(try trashNames().isEmpty)
        #expect(sentinelIsIntact())
    }

    @Test func movesWholeGroupToTrashAndBack() async throws {
        try claudeVersions()
        let before = fake.contents()
        let items = try await ready("claude-cli-versions")
        let report = try await executor().run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.trashed])
        #expect(try trashNames() == ["Claude CLI 旧版本 2.1.1", "Claude CLI 旧版本 2.1.1@abc"])
        #expect(!exists("\(Self.versions)/2.1.1") && !exists("\(Self.versions)/bundles/2.1.1@abc"))
        #expect(exists("\(Self.versions)/2.1.2") && exists("\(Self.versions)/bundles/2.1.3@abc/bin/claude"))

        let entry = try #require(try CleanHistory.load(from: fake.home).batches.first?.entries.first)
        #expect(entry.outcome == .trashed && entry.canRestore)
        #expect(try await executor().restore(entry).outcome == .restored)
        #expect(try trashNames().isEmpty)
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)

        // 记录里标明已经放回，不能再放一次
        let history = try CleanHistory.load(from: fake.home)
        let original = try #require(history.batches.first { $0.kind == .clean }?.entries.first)
        #expect(original.isRestored && !original.canRestore)
        #expect(try await executor().restore(original).outcome == .skipped)
        #expect(try await ready("claude-cli-versions").count == 1)
    }

    @Test func existingTrashIsNeverOverwritten() async throws {
        try claudeVersions()
        try fake.text(".Trash/Claude CLI 旧版本 2.1.1", "user")
        let report = try await executor().run(try await ready("claude-cli-versions"), mode: .real)
        #expect(report.items.map(\.outcome) == [.trashed])
        #expect(try trashNames() == ["Claude CLI 旧版本 2.1.1", "Claude CLI 旧版本 2.1.1 2", "Claude CLI 旧版本 2.1.1@abc"])
        #expect(try String(contentsOfFile: fake.path(".Trash/Claude CLI 旧版本 2.1.1"), encoding: .utf8) == "user")
    }

    @Test func everyRuleTitleWorksAsTrashName() {
        for rule in RuleCatalog.all { #expect(RelativePath.isValid(rule.title + " x") && !isHidden(rule.title)) }
    }

    // MARK: 确认之后发生变化

    /// 预览之后深处多了文件、少了文件、改了内容
    @Test(arguments: ["add", "remove", "edit"], [false, true]) func changeAfterPreviewIsSkipped(_ change: String, late: Bool) async throws {
        try npmCache()
        try fake.program(".local/share/cursor-agent/versions/2026.10.01-aaa/cursor-agent")
        try fake.file(".local/share/cursor-agent/versions/2026.10.01-aaa/deep/x")
        try fake.program(".local/share/cursor-agent/versions/2026.10.16-bbb/cursor-agent")
        try fake.link(".local/bin/agent", to: fake.path(".local/share/cursor-agent/versions/2026.10.16-bbb/cursor-agent"))
        let items = try await ready("npm-cacache", "cursor-agent-versions")
        #expect(items.count == 2)
        let folders = [".npm/_cacache/a", ".local/share/cursor-agent/versions/2026.10.01-aaa/deep"]
        let fake = fake
        @Sendable func alter(_ index: Int) throws {
            let folder = folders[index], file = folder + (index == 0 ? "/b" : "/x")
            switch change {
            case "add": try fake.file(folder + "/new")
            case "remove": try FileManager.default.removeItem(atPath: fake.path(file))
            default: try fake.text(file, "changed")
            }
        }
        // 一种在执行之前，一种在每一项各自复核通过之后
        if !late { for index in folders.indices { try alter(index) } }
        let report = try await executor { step in
            guard late, case .checked(let id) = step else { return }
            do { try alter(id.hasPrefix("npm") ? 0 : 1) } catch { Issue.record(error) }
        }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.skipped, .skipped])
        #expect(exists(".npm/_cacache/a/c") && exists(folders[1]))
        #expect(change != "add" || folders.allSatisfy { exists($0 + "/new") })
        #expect(try trashNames().isEmpty)
    }

    /// 上级目录被换成指向外面的链接
    @Test(arguments: ["checked", "removing"]) func replacedParentNeverReachesOutside(_ moment: String) async throws {
        try npmCache()
        let items = try await ready("npm-cacache")
        let once = Once(), fake = fake
        let report = try await executor { step in
            switch step {
            case .checked where moment == "checked", .removing where moment == "removing":
                once {
                    try FileManager.default.moveItem(atPath: fake.path(".npm"), toPath: fake.path("moved"))
                    try fake.link(".npm", to: fake.outside.path)
                }
            default: break
            }
        }.run(items, mode: .real)
        #expect(sentinelIsIntact())
        // 动手之前换掉：什么都不做；动手之后换掉：继续处理的仍是确认过的那个目录
        #expect(report.items.map(\.outcome) == [moment == "checked" ? .skipped : .deleted])
        #expect(exists("moved/_cacache/a/b") == (moment == "checked"))
        #expect(exists("moved/_logs/keep"))
    }

    @Test func replacedParentWhileMovingToTrash() async throws {
        try claudeVersions()
        let items = try await ready("claude-cli-versions")
        try FileManager.default.createDirectory(at: fake.outside.appending(path: "bundles/2.1.1@abc"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: fake.outside.path + "/2.1.1", withDestinationPath: "x")
        let once = Once(), fake = fake
        let report = try await executor { step in
            guard case .moving = step else { return }
            once {
                try FileManager.default.moveItem(atPath: fake.path(Self.versions), toPath: fake.path("moved"))
                try fake.link(Self.versions, to: fake.outside.path)
            }
        }.run(items, mode: .real)
        // 第一个对象从持有的句柄移走，轮到第二个时发现路径变了，全部恢复
        #expect(report.items.map(\.outcome) == [.failed])
        #expect(exists("moved/2.1.1") && exists("moved/bundles/2.1.1@abc/bin/claude"))
        #expect(FileManager.default.fileExists(atPath: fake.outside.path + "/bundles/2.1.1@abc"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fake.outside.path + "/2.1.1") == "x")
        #expect(try trashNames().isEmpty)
    }

    /// 确认之后、移动之前，同一个名称换成了别的东西：移过去发现不对，原样移回来
    @Test(arguments: ["checked", "moving"]) func replacedItemIsPutBack(_ moment: String) async throws {
        let root = "Library/Caches/com.microsoft.VSCode.ShipIt"
        try fake.file("\(root)/update.abc/Code.app/x")
        let items = try await ready("shipit-vscode")
        let once = Once(), fake = fake
        let report = try await executor { step in
            switch step {
            case .checked where moment == "checked", .moving where moment == "moving":
                once {
                    try FileManager.default.moveItem(atPath: fake.path("\(root)/update.abc"), toPath: fake.path("\(root)/old"))
                    try fake.text("\(root)/update.abc/precious", "precious")
                }
            default: break
            }
        }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [moment == "checked" ? .skipped : .failed])
        #expect(try String(contentsOfFile: fake.path("\(root)/update.abc/precious"), encoding: .utf8) == "precious")
        #expect(exists("\(root)/old/Code.app/x"))
        #expect(try trashNames().isEmpty)
    }

    /// 删到一半冒出新文件：停下来，新文件和还没删的都留着
    @Test func newFileDuringDeletionStops() async throws {
        try npmCache()
        let items = try await ready("npm-cacache")
        let once = Once(), fake = fake
        let report = try await executor { if case .removing("a/c") = $0 { once { try fake.text(".npm/_cacache/a/new", "new") } } }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.partial])
        #expect(report.items[0].removedFiles == 2)
        #expect(report.items[0].message == "里面刚出现了新文件")
        #expect(exists(".npm/_cacache/a/new") && exists(".npm/_cacache/z"))
    }

    @Test func openFileIsNotDeleted() async throws {
        try npmCache()
        let items = try await ready("npm-cacache")
        let reader = try FileHandle(forReadingFrom: URL(filePath: fake.path(".npm/_cacache/a/b")))
        defer { try? reader.close() }
        let report = try await executor().run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.failed])
        #expect(report.items[0].message == "有文件正被别的程序打开")
        #expect(exists(".npm/_cacache/a/b") && exists(".npm/_cacache/z"))
    }

    /// 执行时重新读取进程和配置
    @Test func usageAndConfigAreReadAgain() async throws {
        try npmCache()
        let items = try await ready("npm-cacache")
        let npm = RunningProcess(id: 9, path: "/usr/local/bin/node", arguments: ["npm install x"], startedAt: .now)
        #expect(try await executor(processes: [npm]).run(items, mode: .real).items.map(\.outcome) == [.skipped])
        try RuleConfig.keep(items[0].paths, in: fake.home)
        let report = try await executor().run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.skipped])
        #expect(report.items[0].message?.contains("保留路径") == true)
        #expect(exists(".npm/_cacache/a/b"))
    }

    @Test func itemsThatWereNeverReadyAreRefused() async throws {
        try fake.file(".android/avd/phone")
        try claudeVersions()
        let items = try await fake.scanner().scan().results.flatMap(\.items).filter { $0.state != .ready }
        #expect(items.contains { $0.ruleID == "android-avd" } && items.contains { $0.ruleID == "claude-cli-versions" })
        let before = fake.contents()
        #expect(try await executor().run(items, mode: .real).items.allSatisfy { $0.outcome == .skipped })
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)
    }

    // MARK: 废纸篓

    /// 废纸篓用不了就跳过，绝不改成直接删除
    @Test(arguments: ["missing", "link", "file", "readonly"]) func unusableTrashNeverBecomesDeletion(_ problem: String) async throws {
        try claudeVersions()
        let items = try await ready("claude-cli-versions")
        rmdir(fake.path(".Trash"))
        switch problem {
        case "link": try fake.link(".Trash", to: fake.outside.path)
        case "file": try fake.file(".Trash")
        case "readonly": mkdir(fake.path(".Trash"), 0o500)
        default: break
        }
        let before = fake.contents()
        for mode in [CleanExecutor.Mode.rehearsal, .real] {
            let report = try await executor().run(items, mode: mode)
            #expect(report.items.map(\.outcome) == [.skipped])
            #expect(report.items[0].message?.contains("废纸篓") == true)
        }
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)
    }

    /// 一组里第二个移不过去，第一个要移回来
    @Test func groupIsAllOrNothing() async throws {
        try claudeVersions()
        let items = try await ready("claude-cli-versions")
        let fake = fake
        let report = try await executor { step in
            guard case .moving(let path) = step, path.components.contains("bundles") else { return }
            try? fake.text(".Trash/Claude CLI 旧版本 2.1.1@abc", "user")
        }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.failed])
        #expect(report.items[0].message == "目标位置已经有同名的内容，已恢复原状")
        #expect(exists("\(Self.versions)/2.1.1") && exists("\(Self.versions)/bundles/2.1.1@abc/bin/claude"))
        #expect(try trashNames() == ["Claude CLI 旧版本 2.1.1@abc"])
    }

    // MARK: 日志

    private final class FailingLog: AuditSink, @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        init(after lines: Int) { remaining = lines }
        func append(_ line: AuditLine) throws {
            try lock.withLock {
                guard remaining > 0 else { throw POSIXError(.ENOSPC) }
                remaining -= 1
            }
        }
    }

    /// 计划写不进去就不开始；“即将动手”写不进去就不动手；结果写不进去就不再继续
    @Test(arguments: [0, 1, 2, 3]) func stopsWhenLogFails(_ lines: Int) async throws {
        try npmCache()
        try fake.file("Library/Caches/pip/http/x")
        let items = try await ready("npm-cacache", "pip-http")
        #expect(items.count == 2)
        var executor = executor()
        executor.makeLog = { _ in FailingLog(after: lines) }
        if lines == 0 {
            await #expect(throws: CleanExecutor.StartError.logUnavailable) { try await executor.run(items, mode: .real) }
        } else {
            let report = try await executor.run(items, mode: .real)
            #expect(report.logFailed)
            #expect(report.items.map(\.outcome) == [lines == 1 ? .notStarted : .deleted, .notStarted])
        }
        #expect(exists(".npm/_cacache") == (lines < 2))
        #expect(exists("Library/Caches/pip/http/x"))
    }

    /// 日志目录被换成链接或文件
    @Test(arguments: [false, true]) func unusableLogFolderStopsEverything(_ isLink: Bool) async throws {
        try npmCache()
        let items = try await ready("npm-cacache")
        if isLink { try fake.link("Library/Application Support/iCleaner", to: fake.outside.path) } else { try fake.file("Library/Application Support/iCleaner") }
        await #expect(throws: CleanExecutor.StartError.logUnavailable) { try await executor().run(items, mode: .real) }
        #expect(exists(".npm/_cacache/a/b"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fake.outside.path) == ["_cacache"])
    }

    @Test func logIsCompletePrivateAndReadable() async throws {
        try npmCache()
        try claudeVersions()
        _ = try await executor().run(try await ready("npm-cacache", "claude-cli-versions"), mode: .real)
        let folder = "Library/Application Support/iCleaner/logs"
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: fake.path(folder)).first)
        let text = try String(contentsOfFile: fake.path(folder + "/" + name), encoding: .utf8)
        #expect(text.split(separator: "\n").count == 6)
        #expect(!text.contains(fake.home.path) && text.contains("~/.npm/_cacache"))
        var st = stat()
        #expect(stat(fake.path(folder + "/" + name), &st) == 0 && st.st_mode & 0o777 == 0o600)
        #expect(stat(fake.path(folder), &st) == 0 && st.st_mode & 0o777 == 0o700)

        let batch = try #require(try CleanHistory.load(from: fake.home).batches.first)
        #expect(batch.isFinished && !batch.wasCancelled && batch.availableBefore != nil && batch.availableAfter != nil)
        #expect(batch.entries.map(\.outcome) == [.deleted, .trashed])
        #expect(batch.entries.map(\.removedFiles) == [3, 0])
        #expect(batch.entries.map(\.canRestore) == [false, true])
    }

    // MARK: 取消和重复

    @Test func cancellingFinishesCurrentItemOnly() async throws {
        try npmCache()
        try fake.file("Library/Caches/pip/http/x")
        let items = try await ready("npm-cacache", "pip-http")
        let once = Once()
        let holder = TaskHolder()
        let executor = executor { if case .removing = $0 { once { holder.cancel() } } }
        let task = Task { try await executor.run(items, mode: .real) }
        holder.set(task)
        let report = try await task.value
        #expect(report.wasCancelled)
        #expect(report.items.map(\.outcome) == [.deleted, .notStarted])
        #expect(!exists(".npm/_cacache") && exists("Library/Caches/pip/http/x"))
        #expect(try CleanHistory.load(from: fake.home).batches.first?.wasCancelled == true)
    }

    private final class TaskHolder: @unchecked Sendable {
        private let condition = NSCondition()
        private var task: Task<CleanReport, any Error>?
        func set(_ task: Task<CleanReport, any Error>) { condition.withLock { self.task = task; condition.broadcast() } }
        func cancel() {
            condition.withLock {
                while task == nil { condition.wait() }
                task!.cancel()
            }
        }
    }

    /// 连点两次：第二批拿不到锁；等第一批做完再来，东西已经变了
    @Test func onlyOneBatchRunsAtATime() async throws {
        try npmCache()
        let items = try await ready("npm-cacache")
        let started = AsyncStream<Void>.makeStream(), release = DispatchSemaphore(value: 0), once = Once()
        let slow = executor { if case .checked = $0 { once { started.continuation.yield(); release.wait() } } }
        let first = Task { try await slow.run(items, mode: .real) }
        for await _ in started.stream { break }
        await #expect(throws: CleanExecutor.StartError.alreadyRunning) { try await executor().run(items, mode: .real) }
        release.signal()
        #expect(try await first.value.items.map(\.outcome) == [.deleted])
        #expect(try await executor().run(items, mode: .real).items.map(\.outcome) == [.skipped])
    }

    /// 评审通过之前，真实主目录只能演练
    @Test func realHomeIsNotReleased() throws {
        #expect(!CleanExecutor.isReleasedForRealHome)
        #expect(!executor().isRealHome)
        let real = CleanScanner.Environment(home: try HomeDirectory(), launcherDirectories: [], processes: FakeProcesses(result: ProcessSnapshot(processes: [], isComplete: false)))
        #expect(CleanExecutor(environment: real).isRealHome)
    }
}

@Suite struct RestoreAndHistoryTests {
    static let root = "Library/Caches/com.microsoft.VSCode.ShipIt"
    let fake: FakeHome

    init() throws {
        fake = try FakeHome()
        try fake.directory(".Trash")
        try fake.directory("Library/Application Support")
        try fake.file("\(Self.root)/update.abc/x")
    }

    private var executor: CleanExecutor { CleanExecutor(environment: fake.environment()) }

    private func trashed() async throws -> CleanHistory.Entry {
        let items = try await fake.scanner().scan("shipit-vscode").items
        #expect(try await executor.run(items, mode: .real).items.map(\.outcome) == [.trashed])
        return try #require(try CleanHistory.load(from: fake.home).batches.first?.entries.first)
    }

    @Test(arguments: ["occupied", "emptied", "replaced", "parentGone", "parentIsLink"]) func restoreRefusesWhenUnsure(_ problem: String) async throws {
        let entry = try await trashed()
        let inTrash = fake.path(".Trash/" + entry.moves[0].trashName)
        switch problem {
        case "occupied": try fake.text("\(Self.root)/update.abc", "new")
        case "emptied": try FileManager.default.removeItem(atPath: inTrash)
        case "replaced":
            try FileManager.default.moveItem(atPath: inTrash, toPath: fake.path("aside"))
            try FileManager.default.createDirectory(atPath: inTrash, withIntermediateDirectories: false)
        case "parentGone": try FileManager.default.removeItem(atPath: fake.path(Self.root))
        default:
            try FileManager.default.removeItem(atPath: fake.path(Self.root))
            try FileManager.default.createDirectory(at: fake.outside, withIntermediateDirectories: true)
            try fake.link(Self.root, to: fake.outside.path)
        }
        let before = fake.contents().filter { !$0.key.contains("iCleaner") }
        let result = try await executor.restore(entry)
        #expect(result.outcome == .skipped && result.message != nil)
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)
    }

    /// 日志只是数据：改了里面的位置，也不能把东西放到别处
    @Test(arguments: [
        "~/Documents/x", "~/Library/Caches/com.microsoft.VSCode.ShipIt", "~/Library/Caches/com.microsoft.VSCode.ShipIt/../x",
        "~/Library/LaunchAgents/x", "/etc/x", "Library/Caches/com.microsoft.VSCode.ShipIt/x", "~/Library/Caches/com.microsoft.VSCode.ShipIt/.git",
    ]) func tamperedLogCannotChooseDestination(_ path: String) async throws {
        var entry = try await trashed()
        for folder in ["Documents", "Library/LaunchAgents"] { try fake.directory(folder) }
        entry.moves = [.init(path: path, trashName: entry.moves[0].trashName, device: entry.moves[0].device, inode: entry.moves[0].inode)]
        let before = fake.contents().filter { !$0.key.contains("iCleaner") }
        #expect(try await executor.restore(entry).outcome == .skipped)
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)
    }

    /// 动手之后没来得及写结果就退出：只核对现状，不自动重做
    @Test(arguments: [false, true]) func interruptedBatchIsOnlyReported(_ moved: Bool) async throws {
        let entry = try await trashed()
        let folder = "Library/Application Support/iCleaner/logs"
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: fake.path(folder)).first)
        let lines = try String(contentsOfFile: fake.path(folder + "/" + name), encoding: .utf8).split(separator: "\n")
        // 只留计划和“即将动手”，最后一行写了一半
        try fake.text(folder + "/" + name, lines[..<2].joined(separator: "\n") + "\n" + lines[2].prefix(20))
        if !moved { try FileManager.default.moveItem(atPath: fake.path(".Trash/" + entry.moves[0].trashName), toPath: fake.path("\(Self.root)/update.abc")) }

        let batch = try #require(try CleanHistory.load(from: fake.home).batches.first)
        #expect(!batch.isFinished)
        let found = batch.entries[0]
        #expect(found.outcome == nil)
        #expect(found.message?.contains(moved ? "已经没有了" : "还在") == true)
        #expect(try await executor.restore(found).outcome == (moved ? .restored : .skipped))
        #expect(FileManager.default.fileExists(atPath: fake.path("\(Self.root)/update.abc/x")))
    }

    @Test func damagedLogIsListedNotHidden() async throws {
        _ = try await trashed()
        let folder = "Library/Application Support/iCleaner/logs"
        try fake.text(folder + "/2027-01-01-000000-abcdef01.jsonl", "{}\n")
        try fake.text(folder + "/notes.txt", "x")
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.batches.count == 1)
        #expect(history.damaged == ["2027-01-01-000000-abcdef01.jsonl"])
    }

    /// 只清自己起名的旧日志
    @Test func oldLogsAreDiscarded() async throws {
        let folder = "Library/Application Support/iCleaner/logs"
        for name in ["2026-01-01-000000-abcdef01.jsonl", "2026-01-01-000000-abcdef01.jsonl.bak", "2026-13-01-000000-abcdef01.jsonl", "notes.txt"] { try fake.text(folder + "/" + name, "x") }
        _ = try await trashed()
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: fake.path(folder)))
        #expect(left.count == 4 && !left.contains("2026-01-01-000000-abcdef01.jsonl"))
    }
}

@Suite struct KeepPathTests {
    @Test func keepingIsRememberedAndCanBeUndone() async throws {
        let fake = try FakeHome()
        try fake.file(".npm/_cacache/x")
        try fake.config(#"{"version":1,"minIdleHours":{"pip-http":5},"keepPaths":["~/opt/有用"]}"#)
        let item = try #require(try await fake.scanner().scan("npm-cacache")["_cacache"])
        try RuleConfig.keep(item.paths, in: fake.home)
        try RuleConfig.keep(item.paths, in: fake.home)
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.userKept])
        let config = try RuleConfig.load(from: fake.home).get()
        #expect(config.keepPaths.map(\.displayPath) == ["~/opt/有用", "~/.npm/_cacache"])
        #expect(config.minIdleHours == ["pip-http": 5])

        try RuleConfig.stopKeeping(item.paths, in: fake.home)
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.state == .ready)
        #expect(try RuleConfig.load(from: fake.home).get().keepPaths.map(\.displayPath) == ["~/opt/有用"])
    }

    /// 看不懂的配置不去改，免得盖掉用户写的内容
    @Test func invalidConfigIsLeftAlone() throws {
        let fake = try FakeHome()
        try fake.config(#"{"version":1,"oops":1}"#)
        #expect(throws: RuleConfig.Invalid.self) { try RuleConfig.keep([try RelativePath(".npm/_cacache")], in: fake.home) }
        #expect(try String(contentsOfFile: fake.path("Library/Application Support/iCleaner/config.json"), encoding: .utf8) == #"{"version":1,"oops":1}"#)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fake.path("Library/Application Support/iCleaner")) == ["config.json"])
    }
}
