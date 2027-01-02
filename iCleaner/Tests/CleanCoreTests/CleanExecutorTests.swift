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
        #expect(try await executor().restore(entry).items[0].outcome == .restored)
        #expect(try trashNames().isEmpty)
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)

        // 记录里标明已经放回，不能再放一次
        let history = try CleanHistory.load(from: fake.home)
        let original = try #require(history.batches.first { $0.kind == .clean }?.entries.first)
        #expect(original.isRestored && !original.canRestore)
        #expect(try await executor().restore(original).items[0].outcome == .skipped)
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
        #expect(executor().hasTrashAccess == (problem != "readonly"))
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

    /// 移前一个的时候，后一个里面冒出没确认过的文件；或者核对完、移动之前才冒出来。都不能跟着进废纸篓
    @Test(arguments: [false, true], ["add", "remove", "edit"]) func laterTargetIsCheckedAgain(_ isLastMoment: Bool, change: String) async throws {
        try claudeVersions()
        let items = try await ready("claude-cli-versions")
        let once = Once(), fake = fake, folder = "\(Self.versions)/bundles/2.1.1@abc/bin"
        let report = try await executor { step in
            guard case .moving(let path) = step, path.components.contains("bundles") == isLastMoment else { return }
            once {
                switch change {
                case "add": try fake.text(folder + "/new", "new")
                case "remove": try FileManager.default.removeItem(atPath: fake.path(folder + "/claude"))
                default: try fake.text(folder + "/claude", "changed")
                }
            }
        }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.failed])
        // 启动文件没了，规则就不再选它：还没移第一个就停下，不用退回
        #expect(report.items[0].message?.hasSuffix("已恢复原状") == (isLastMoment || change != "remove"))
        #expect(try trashNames().isEmpty)
        #expect(exists("\(Self.versions)/2.1.1") && exists(folder))
        #expect(exists(folder + "/new") == (change == "add"))
    }

    /// 退回时，废纸篓里的已经被换成别的东西：不能把它当成刚移走的那个搬回去
    @Test(arguments: [false, true]) func rollbackOnlyMovesWhatWasMoved(_ isRightAfterMove: Bool) async throws {
        try claudeVersions()
        let items = try await ready("claude-cli-versions")
        let once = Once(), fake = fake, link = ".Trash/Claude CLI 旧版本 2.1.1"
        let report = try await executor { step in
            let isMoment = switch step {
            case .moved: isRightAfterMove
            case .moving(let path): !isRightAfterMove && path.components.contains("bundles")
            default: false
            }
            guard isMoment else { return }
            once {
                try FileManager.default.moveItem(atPath: fake.path(link), toPath: fake.path("aside"))
                try fake.text(link, "unrelated")
                if !isRightAfterMove { try fake.text(link + "@abc", "user") }
            }
        }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.partial])
        #expect(report.items[0].message?.contains("请自己核对") == true)
        #expect(try String(contentsOfFile: fake.path(link), encoding: .utf8) == "unrelated")
        #expect(exists("aside") && !exists("\(Self.versions)/2.1.1") && exists("\(Self.versions)/bundles/2.1.1@abc/bin/claude"))
        // 记录里留着对不上的那个，不能一键放回
        let entry = try #require(try CleanHistory.load(from: fake.home).batches.first?.entries.first)
        #expect(entry.outcome == .partial && entry.recovery == .lost && entry.moves.count == 2)
    }

    /// 复核之后、动手之前收紧了设置
    @Test(arguments: [
        #"{"version":1,"disabledRules":["RULE"]}"#, #"{"version":1,"minIdleHours":{"RULE":9000}}"#, #"{"version":1,"keepPaths":["~/elsewhere"]}"#, "{}",
    ], ["npm-cacache", "claude-cli-versions"]) func configChangeStopsTheItem(_ config: String, rule: String) async throws {
        try npmCache()
        try claudeVersions()
        let items = try await ready(rule)
        #expect(items.count == 1)
        let before = fake.contents(), once = Once(), fake = fake
        let report = try await executor { if case .checked = $0 { once { try fake.config(config.replacing("RULE", with: rule)) } } }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.skipped])
        #expect(report.items[0].message == "设置刚刚改过，请重新扫描")
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)
    }

    /// 整棵核对要花时间，手动编辑又不会等锁：全部核对完、动手前一刻改的设置也要算数
    @Test(arguments: ["npm-cacache", "claude-cli-versions"]) func configChangeAfterLastCheckStopsTheItem(_ rule: String) async throws {
        try npmCache()
        try claudeVersions()
        let items = try await ready(rule)
        let before = fake.contents(), once = Once(), fake = fake
        let report = try await executor { step in
            let isLastMoment = switch step {
            case .ready: rule == "npm-cacache"
            case .moving: true
            default: false
            }
            if isLastMoment { once { try fake.config(#"{"version":1,"disabledRules":["\#(rule)"]}"#) } }
        }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.failed])
        #expect(report.items[0].message == "设置刚刚改过，请重新扫描")
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)
    }

    /// 核对期间点“始终保留”：等这一项做完才保存成功，不会先报成功、随后又被删掉
    @Test func keepingWaitsForTheItemInProgress() async throws {
        try npmCache()
        let items = try await ready("npm-cacache")
        let home = fake.home, events = Events(), finished = DispatchSemaphore(value: 0)
        let report = try await executor { step in
            switch step {
            case .ready:
                Thread.detachNewThread {
                    do { try RuleConfig.keep(items[0].paths, in: home); events.add("kept") } catch { Issue.record(error) }
                    finished.signal()
                }
                // 没有锁的话，这点时间足够它保存完
                usleep(100_000)
            case .removing(""): events.add("last removal")
            default: break
            }
        }.run(items, mode: .real)
        await withCheckedContinuation { done in DispatchQueue.global().async { finished.wait(); done.resume() } }
        #expect(report.items.map(\.outcome) == [.deleted])
        #expect(events.all == ["last removal", "kept"])
        #expect(try RuleConfig.load(from: home).get().keepPaths == items[0].paths)
    }

    private static let npmInstall = RunningProcess(id: 9, path: "/usr/local/bin/node", arguments: ["npm install x"], startedAt: .now)

    /// 切换到要清理的那个版本
    private static func switchLauncher(_ fake: FakeHome) throws {
        try FileManager.default.removeItem(atPath: fake.path(".local/bin/claude"))
        try fake.link(".local/bin/claude", to: fake.path("\(versions)/2.1.1"))
    }

    /// 等配置锁的时候，外面启动了程序或切换了版本：要用等完之后的情况判断，连“即将动手”都不该写
    @Test(arguments: ["npm-cacache", "claude-cli-versions"]) func factsAreReadAfterWaitingForTheLock(_ rule: String) async throws {
        try npmCache()
        try claudeVersions()
        let items = try await ready(rule)
        let processes = ChangingProcesses()
        var environment = fake.environment()
        environment.processes = processes
        var lock = try AppFolder(creatingIn: fake.home).lockConfig(waits: false)
        #expect(lock != nil)
        let running = Task { [executor = CleanExecutor(environment: environment)] in try await executor.run(items, mode: .real) }
        // 计划写好之后就在等锁了
        let logs = fake.path("Library/Application Support/iCleaner/logs")
        while ((try? FileManager.default.contentsOfDirectory(atPath: logs)) ?? []).isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(150))
        processes.set([Self.npmInstall])
        try Self.switchLauncher(fake)
        withExtendedLifetime(lock) {}
        lock = nil
        #expect(try await running.value.items.map(\.outcome) == [.skipped])
        #expect(exists(".npm/_cacache/a/b") && exists("\(Self.versions)/2.1.1") && exists("\(Self.versions)/bundles/2.1.1@abc/bin/claude"))
        #expect(try trashNames().isEmpty)
    }

    /// 锁一直在别人手里：不能一直等下去，跳过并说明；等的时候也能取消
    @Test(arguments: [false, true]) func busySettingsNeverBlockCleaning(_ cancels: Bool) async throws {
        try npmCache()
        let items = try await ready("npm-cacache"), before = fake.contents()
        let lock = try AppFolder(creatingIn: fake.home).lockConfig(waits: false)
        let started = ContinuousClock.now
        let running = Task { [executor = executor()] in try await executor.run(items, mode: .real) }
        if cancels { running.cancel() }
        let report = try await running.value
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(report.items.map(\.outcome) == [cancels ? .notStarted : .skipped] && report.wasCancelled == cancels)
        if !cancels { #expect(report.items[0].message == "设置正在被修改，请稍后再试") }
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before.filter { !$0.key.contains("iCleaner") })
        withExtendedLifetime(lock) {}
    }

    /// 两个锁指向同一个文件会自己等自己：直接拒绝开始
    @Test func sharedLockFileIsRefused() async throws {
        try npmCache()
        let items = try await ready("npm-cacache")
        try fake.text("Library/Application Support/iCleaner/config.lock", "")
        try FileManager.default.linkItem(atPath: fake.path("Library/Application Support/iCleaner/config.lock"), toPath: fake.path("Library/Application Support/iCleaner/execution.lock"))
        await #expect(throws: CleanExecutor.StartError.logUnavailable) { try await executor().run(items, mode: .real) }
        #expect(throws: FileSystemError.self) { try RuleConfig.keep(items[0].paths, in: fake.home) }
        #expect(exists(".npm/_cacache/a/b"))
    }

    /// 整棵核对期间启动了程序、或者切换了版本：动手前一刻要能发现。一组里移走第一个之后才切换的，要退回
    @Test(arguments: [0, 1, 2]) func useIsCheckedRightBeforeActing(_ moves: Int) async throws {
        try npmCache()
        try claudeVersions()
        let items = try await ready(moves == 0 ? "npm-cacache" : "claude-cli-versions")
        let processes = ChangingProcesses(), fake = fake, count = Events()
        var environment = fake.environment()
        environment.processes = processes
        var executor = CleanExecutor(environment: environment)
        executor.onStep = { step in
            switch step {
            case .ready where moves == 0: processes.set([Self.npmInstall])
            case .moving:
                count.add("moving")
                if count.all.count == moves { do { try Self.switchLauncher(fake) } catch { Issue.record(error) } }
            default: break
            }
        }
        let report = try await executor.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.failed])
        #expect(exists(".npm/_cacache/a/b") && exists("\(Self.versions)/2.1.1") && exists("\(Self.versions)/bundles/2.1.1@abc/bin/claude"))
        #expect(try trashNames().isEmpty)
    }

    /// 上级目录被挪到“文稿”里，原处换成新的：手里的句柄仍然能用，但位置已经不对，不能动里面的东西。
    /// 发生在最后复查期间要停下，发生在移动之后要退回到它现在所在的目录
    @Test(arguments: [false, true]) func movedParentIsNotTouched(_ isAfterMove: Bool) async throws {
        let parent = "Library/Caches/com.microsoft.VSCode.ShipIt"
        try fake.file("\(parent)/update.abc/x")
        try fake.directory("Documents")
        let items = try await ready("shipit-vscode")
        #expect(items.count == 1)
        let processes = ChangingProcesses(), fake = fake, moved = Events()
        var environment = fake.environment()
        environment.processes = processes
        @Sendable func moveParent() {
            do {
                try FileManager.default.moveItem(atPath: fake.path(parent), toPath: fake.path("Documents/saved"))
                try fake.directory(parent)
            } catch { Issue.record(error) }
        }
        var executor = CleanExecutor(environment: environment)
        executor.onStep = { step in
            switch step {
            case .moving where !isAfterMove: processes.onNextSnapshot(moveParent)
            case .moved:
                moved.add("moved")
                if isAfterMove { moveParent() }
            default: break
            }
        }
        #expect(try await executor.run(items, mode: .real).items.map(\.outcome) == [.failed])
        // 能提前发现的就不该先移走再退回
        #expect(moved.all.isEmpty == !isAfterMove)
        #expect(exists("Documents/saved/update.abc/x") && !exists("\(parent)/update.abc"))
        #expect(try trashNames().isEmpty)
    }

    /// 核对期间退回了旧版本：入口没有指向要清理的那个，但它变成“比当前版本新”，应该保留
    @Test func downgradeDuringTheCheckStopsTheItem() async throws {
        try claudeVersions()
        try fake.program("\(Self.versions)/bundles/2.1.4@abc/bin/claude")
        try fake.link("\(Self.versions)/2.1.4", to: "bundles/2.1.4@abc/bin/claude")
        try FileManager.default.removeItem(atPath: fake.path(".local/bin/claude"))
        try fake.link(".local/bin/claude", to: fake.path("\(Self.versions)/2.1.4"))
        let items = try await ready("claude-cli-versions").filter { $0.name == "2.1.2" }
        #expect(items.count == 1)
        let fake = fake
        let report = try await executor { step in
            guard case .ready = step else { return }
            do { try Self.switchLauncher(fake) } catch { Issue.record(error) }
        }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.failed] && report.items[0].message == BlockReason(.newerThanCurrent).message)
        #expect(exists("\(Self.versions)/2.1.2") && exists("\(Self.versions)/bundles/2.1.2@abc/bin/claude"))
        #expect(try trashNames().isEmpty)
    }

    /// 版本链接已经移走、实体还没移的时候有变化：实体仍按原来的版本判断，不能跟着移走
    @Test(arguments: ["downgrade", "pin", "reinstall"]) func changeBetweenGroupMovesRollsBack(_ change: String) async throws {
        try claudeVersions()
        try fake.program("\(Self.versions)/bundles/2.1.4@abc/bin/claude")
        try fake.link("\(Self.versions)/2.1.4", to: "bundles/2.1.4@abc/bin/claude")
        try FileManager.default.removeItem(atPath: fake.path(".local/bin/claude"))
        try fake.link(".local/bin/claude", to: fake.path("\(Self.versions)/2.1.4"))
        let items = try await ready("claude-cli-versions").filter { $0.name == "2.1.2" }
        #expect(items.first?.paths.count == 2)
        let once = Once(), fake = fake, target = "bundles/2.1.2@abc/bin/claude"
        let report = try await executor { step in
            guard case .moved = step else { return }
            once {
                switch change {
                case "downgrade": try Self.switchLauncher(fake)
                case "pin": try fake.link("\(Self.versions)/pinned", to: target)
                default: try fake.link("\(Self.versions)/2.1.2", to: target)
                }
            }
        }.run(items, mode: .real)
        #expect(exists("\(Self.versions)/2.1.2") && exists("\(Self.versions)/\(target)"))
        if change == "reinstall" {
            // 原位置已经有了重新装的，移走的那个放不回去，要如实说
            #expect(report.items.map(\.outcome) == [.partial])
            #expect(try trashNames() == ["Claude CLI 旧版本 2.1.2"])
        } else {
            let reason = BlockReason(change == "pin" ? .sharedBundle : .newerThanCurrent)
            #expect(report.items.map(\.outcome) == [.failed] && report.items[0].message == reason.message + "，已恢复原状")
            #expect(try trashNames().isEmpty)
        }
    }

    /// 规则列不出这一项了，就是有变化，不能当作没问题
    @Test func missingCandidateIsAProblem() async throws {
        try claudeVersions()
        let item = try #require(try await ready("claude-cli-versions").first), scanner = fake.scanner()
        #expect(try scanner.lastMomentProblem(with: item) == nil)
        for path in item.paths { try FileManager.default.removeItem(atPath: fake.path(path.components.joined(separator: "/"))) }
        #expect(try scanner.lastMomentProblem(with: item)?.code == .changedSinceScan)
    }

    /// 直接删除前，最后一次查完进程就不能再去列整个目录：东西多的时候很慢，这期间工具可能已经启动。
    /// 列目录会更新它的访问时间，据此判断
    @Test(arguments: [
        ("homebrew-downloads", "Library/Caches/Homebrew/downloads", String(repeating: "a", count: 64) + "--x.tar.gz"),
        ("npm-cacache", ".npm", "_cacache/x"), ("pip-http", "Library/Caches/pip", "http/x"), ("node-gyp-headers", "Library/Caches/node-gyp", "22.1.0/x"),
    ]) func nothingIsListedAfterTheLastProcessCheck(_ rule: String, root: String, file: String) async throws {
        try fake.file("\(root)/\(file)")
        let items = try await ready(rule), path = fake.path(root)
        #expect(items.count == 1)
        @Sendable func accessed() -> Int { var st = stat(); return lstat(path, &st) == 0 ? st.st_atimespec.tv_sec : -1 }
        #expect(accessed() > 1000)
        let processes = ChangingProcesses(), times = Events()
        var environment = fake.environment()
        environment.processes = processes
        var executor = CleanExecutor(environment: environment)
        executor.onStep = { step in
            switch step {
            case .ready:
                processes.onNextSnapshot {
                    var old = [timeval(tv_sec: 1000, tv_usec: 0), timeval(tv_sec: Int(Date().timeIntervalSince1970), tv_usec: 0)]
                    utimes(path, &old)
                }
            case .removing: times.add("\(accessed())")
            default: break
            }
        }
        #expect(try await executor.run(items, mode: .real).items.map(\.outcome) == [.deleted])
        #expect(times.all.first == "1000")
    }

    /// 核对期间 Cursor 开始安装新版本：整条规则都要停
    @Test func installDuringTheCheckStopsTheItem() async throws {
        let root = ".local/share/cursor-agent"
        for version in ["2026.10.01-aaa", "2026.10.16-bbb"] { try fake.program("\(root)/versions/\(version)/cursor-agent") }
        try fake.link(".local/bin/cursor-agent", to: fake.path("\(root)/versions/2026.10.16-bbb/cursor-agent"))
        let items = try await ready("cursor-agent-versions")
        #expect(items.map(\.name) == ["2026.10.01-aaa"])
        let fake = fake
        let report = try await executor { step in
            guard case .ready = step else { return }
            do {
                try fake.file("\(root)/.install.lock", bytes: 0)
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(48 * 3600)], ofItemAtPath: fake.path("\(root)/.install.lock"))
            } catch { Issue.record(error) }
        }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.failed] && report.items[0].message == BlockReason(.updateInProgress).message)
        #expect(exists("\(root)/versions/2026.10.01-aaa/cursor-agent"))
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        var all: [String] { lock.withLock { names } }
        func add(_ name: String) { lock.withLock { names.append(name) } }
    }

    /// 移第一个时才改的设置：第二个不再移，第一个退回
    @Test func configChangeBetweenMovesRollsBack() async throws {
        try claudeVersions()
        let items = try await ready("claude-cli-versions")
        let once = Once(), fake = fake
        let report = try await executor { if case .moved = $0 { once { try fake.config(#"{"version":1,"keepLatest":{"claude-cli-versions":3}}"#) } } }.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.failed])
        #expect(exists("\(Self.versions)/2.1.1") && exists("\(Self.versions)/bundles/2.1.1@abc/bin/claude"))
        #expect(try trashNames().isEmpty)
    }

    /// 只移除了空目录，也是动过了
    @Test func removedFolderCountsAsPartial() async throws {
        try fake.directory(".npm/_cacache/a")
        try fake.file(".npm/_cacache/z")
        let items = try await ready("npm-cacache")
        let reader = try FileHandle(forReadingFrom: URL(filePath: fake.path(".npm/_cacache/z")))
        defer { try? reader.close() }
        let report = try await executor().run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.partial])
        #expect(report.items[0].removedFiles == 0)
        #expect(!exists(".npm/_cacache/a") && exists(".npm/_cacache/z"))
        #expect(try CleanHistory.load(from: fake.home).batches.first?.entries.first?.outcome == .partial)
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

    /// 真实主目录只放行一条移入废纸篓的规则：其余的演练不通过，绕过演练直接执行也不动
    @Test func realHomeOnlyAllowsReleasedRules() async throws {
        #expect(CleanExecutor.releasedForRealHome == ["cursor-agent-versions"])
        #expect(RuleCatalog.all.filter { CleanExecutor.releasedForRealHome.contains($0.id) }.map(\.action) == [.trash])
        let root = ".local/share/cursor-agent/versions", update = "Library/Caches/com.microsoft.VSCode.ShipIt/update.abc"
        try npmCache()
        try fake.file("\(update)/x")
        try fake.program("\(root)/2026.10.16-bbb/cursor-agent")
        try fake.link(".local/bin/cursor-agent", to: fake.path("\(root)/2026.10.16-bbb/cursor-agent"))
        try fake.file("\(root)/.2026.11.11-ccc/x")
        let items = try await ready("npm-cacache", "cursor-agent-versions", "shipit-vscode")
        #expect(items.map(\.ruleID) == ["npm-cacache", "cursor-agent-versions", "shipit-vscode"] && items[1].name == ".2026.11.11-ccc")
        var executor = executor { if case .removing(let path) = $0 { Issue.record("不该删除 \(path)") } }
        executor.treatsAsRealHome = true
        #expect(executor.canCleanForReal)

        let rehearsal = try await executor.run(items)
        #expect(rehearsal.items.map(\.outcome) == [.skipped, .wouldClean, .skipped])
        #expect(rehearsal.items[0].message == "这一类还没有开放真实清理")
        func others() -> [String: String] { fake.contents().filter { $0.key.contains("/.npm") || $0.key.contains("ShipIt") || $0.key.contains("-bbb") } }
        let before = others()
        #expect(before.count > 8)
        let report = try await executor.run(items, mode: .real)
        #expect(report.items.map(\.outcome) == [.skipped, .trashed, .skipped])
        #expect(others() == before && !exists("\(root)/.2026.11.11-ccc"))
        for item in [items[0], items[2]] { #expect(try await executor.run([item], mode: .real).items.map(\.outcome) == [.skipped]) }
        #expect(others() == before)

        let entry = try #require(try CleanHistory.load(from: fake.home).batches.flatMap(\.entries).first { $0.recovery == .possible })
        #expect(try await executor.restore(entry).items.map(\.outcome) == [.restored])
        #expect(exists("\(root)/.2026.11.11-ccc/x"))
    }

    @Test func realHomeIsRecognized() throws {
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
        return try latestCleaning()
    }

    /// 同一秒里的几批，文件名分不出先后，所以按批次号取
    private func latestCleaning() throws -> CleanHistory.Entry {
        try #require(try CleanHistory.load(from: fake.home).batches.filter { $0.kind == .clean }.max { $0.sequence < $1.sequence }?.entries.first)
    }

    private static let logs = "Library/Application Support/iCleaner/logs"

    private func logNames() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: fake.path(Self.logs)).sorted() }

    /// 改写唯一的那份日志
    private func rewriteLog(_ change: ([String]) -> [String]) throws {
        let path = Self.logs + "/" + (try #require(try logNames().first))
        let lines = try String(contentsOfFile: fake.path(path), encoding: .utf8).split(separator: "\n").map(String.init)
        try fake.text(path, change(lines).joined(separator: "\n") + "\n")
    }

    /// 一组两个处理对象：版本链接和它的实体
    private func trashedGroup() async throws -> CleanHistory.Entry {
        let versions = CleanExecutorTests.versions
        for version in ["2.1.1", "2.1.2", "2.1.3"] {
            try fake.program("\(versions)/bundles/\(version)@abc/bin/claude")
            try fake.link("\(versions)/\(version)", to: "bundles/\(version)@abc/bin/claude")
        }
        try fake.link(".local/bin/claude", to: fake.path("\(versions)/2.1.3"))
        let items = try await fake.scanner().scan("claude-cli-versions").items.filter { $0.state == .ready }
        #expect(try await executor.run(items, mode: .real).items.map(\.outcome) == [.trashed])
        return try #require(try CleanHistory.load(from: fake.home).batches.first?.entries.first)
    }

    private func move(_ from: String, _ to: String) throws { try FileManager.default.moveItem(atPath: fake.path(from), toPath: fake.path(to)) }
    private func exists(_ path: String) -> Bool { (try? FileManager.default.attributesOfItem(atPath: fake.path(path))) != nil }
    private static let link = CleanExecutorTests.versions + "/2.1.1", bundle = CleanExecutorTests.versions + "/bundles/2.1.1@abc"
    private static let trashedLink = ".Trash/Claude CLI 旧版本 2.1.1", trashedBundle = ".Trash/Claude CLI 旧版本 2.1.1@abc"

    /// 一组里有一个找不到了：不能只放回剩下的，再说“已放回”
    @Test(arguments: [false, true]) func incompleteGroupIsNotRestored(_ wasInterrupted: Bool) async throws {
        _ = try await trashedGroup()
        if wasInterrupted { try rewriteLog { Array($0[..<2]) } }
        try move(Self.trashedBundle, ".Trash/renamed")
        let entry = try #require(try CleanHistory.load(from: fake.home).batches.first?.entries.first)
        #expect(entry.recovery == .lost && !entry.canRestore)
        #expect(try await executor.restore(entry).items[0].outcome == .skipped)
        #expect(!exists(Self.link) && exists(Self.trashedLink))
        // 找回来之后又可以放回
        try move(".Trash/renamed", Self.trashedBundle)
        #expect(try await executor.restore(entry).items[0].outcome == .restored)
        #expect(exists(Self.link) && exists(Self.bundle + "/bin/claude"))
    }

    /// 放回到一半卡住：第一个已经在原处，第二个还在废纸篓。冲突解除后可以接着放
    @Test func partialRestoreCanContinue() async throws {
        let entry = try await trashedGroup()
        let fake = fake
        var blocked = executor
        blocked.onStep = { step in
            guard case .moving(let path) = step, path.components.contains("bundles") else { return }
            try? fake.text(Self.bundle, "conflict")
            try? fake.text(Self.trashedLink, "conflict")
        }
        #expect(try await blocked.restore(entry).items[0].outcome == .partial)
        #expect(exists(Self.trashedBundle))
        for conflict in [Self.bundle, Self.trashedLink] {
            #expect(try String(contentsOfFile: fake.path(conflict), encoding: .utf8) == "conflict")
            try FileManager.default.removeItem(atPath: fake.path(conflict))
        }

        let entries = try CleanHistory.load(from: fake.home).batches.flatMap(\.entries)
        #expect(entries.filter(\.canRestore).map(\.id) == [entry.id])
        #expect(entries.first(where: \.canRestore)?.waiting.map(\.path) == ["~/" + Self.bundle])
        #expect(try await executor.restore(entry).items[0].outcome == .restored)
        #expect(exists(Self.link) && exists(Self.bundle + "/bin/claude"))
        let after = try CleanHistory.load(from: fake.home)
        #expect(after.damaged.isEmpty && after.entry(entry.id)?.isRestored == true)
        #expect(after.batches.flatMap(\.entries).filter(\.canRestore).isEmpty)
    }

    /// 清理时只移走了一半，又没能退回：之后按整组核对，另一半不见了就不能只放回这一半
    @Test(arguments: [false, true]) func partialCleanIsJudgedAsAGroup(_ isOtherHalfMissing: Bool) async throws {
        let versions = CleanExecutorTests.versions
        for version in ["2.1.1", "2.1.2", "2.1.3"] {
            try fake.program("\(versions)/bundles/\(version)@abc/bin/claude")
            try fake.link("\(versions)/\(version)", to: "bundles/\(version)@abc/bin/claude")
        }
        try fake.link(".local/bin/claude", to: fake.path("\(versions)/2.1.3"))
        let items = try await fake.scanner().scan("claude-cli-versions").items.filter { $0.state == .ready }
        let fake = fake
        var blocked = executor
        blocked.onStep = { step in
            guard case .moving(let path) = step, path.components.contains("bundles") else { return }
            try? fake.text(Self.trashedBundle, "conflict")
            try? fake.text(Self.link, "conflict")
        }
        #expect(try await blocked.run(items, mode: .real).items.map(\.outcome) == [.partial])
        try FileManager.default.removeItem(atPath: fake.path(Self.link))
        if isOtherHalfMissing { try move(Self.bundle, "aside") }

        let entry = try #require(try CleanHistory.load(from: fake.home).batches.first?.entries.first)
        #expect(entry.moves.count == 2 && entry.waiting.count == 1)
        #expect(entry.recovery == (isOtherHalfMissing ? .lost : .possible))
        #expect(try await executor.restore(entry).items[0].outcome == (isOtherHalfMissing ? .skipped : .restored))
        #expect(exists(Self.link) == !isOtherHalfMissing && exists(Self.trashedLink) == isOtherHalfMissing)
    }

    /// 过了保留期，只要还能放回，记录就留着；放回之后才清
    @Test func expiredLogStaysWhileRestorable() async throws {
        let entry = try await trashed()
        func later(_ days: Double) -> CleanExecutor { CleanExecutor(environment: fake.environment(hoursLater: days * 24)) }
        // 别的批次也不能把它清掉
        try fake.file("Library/Caches/pip/http/x")
        let other = try await CleanScanner(environment: fake.environment(hoursLater: 24 * 99)).scan("pip-http").items
        #expect(try await later(99).run(other, mode: .real).items.map(\.outcome) == [.deleted])
        #expect(try logNames().contains(entry.batch))

        #expect(try await later(100).restore(entry).items[0].outcome == .restored)
        #expect(FileManager.default.fileExists(atPath: fake.path("\(Self.root)/update.abc/x")))
        #expect(try logNames().contains(entry.batch))
        try fake.file("Library/Caches/pip/http/x")
        let last = try await CleanScanner(environment: fake.environment(hoursLater: 24 * 101)).scan("pip-http").items
        _ = try await later(101).run(last, mode: .real)
        #expect(try !logNames().contains(entry.batch))
    }

    /// 放回记录被改成指向另一次清理：身份对不上，不能遮住还在废纸篓里的东西
    @Test func restoreRecordMustMatchItsSource() async throws {
        let first = try await trashed()
        #expect(try await executor.restore(first).items[0].outcome == .restored)
        let restoreLog = try #require(try CleanHistory.load(from: fake.home).batches.first { $0.kind == .restore }?.id)
        // 同一个位置换成新的目录，再清理一次
        try FileManager.default.removeItem(atPath: fake.path("\(Self.root)/update.abc"))
        try fake.file("\(Self.root)/update.abc/x")
        let items = try await fake.scanner().scan("shipit-vscode").items
        #expect(try await executor.run(items, mode: .real).items.map(\.outcome) == [.trashed])
        let second = try #require(try CleanHistory.load(from: fake.home).batches.flatMap(\.entries).first(where: \.canRestore))
        #expect(second.batch != first.batch)

        let path = Self.logs + "/" + restoreLog
        let text = try String(contentsOfFile: fake.path(path), encoding: .utf8)
        try fake.text(path, text.replacing(first.batch, with: second.batch))
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.damaged == [restoreLog])
        #expect(history.entry(second.id)?.recovery == .possible)
        // 单独看是完好的，和别的批次矛盾：过期了也要留着给人看
        try await cleanSomethingElse(onDay: 100)
        #expect(try logNames().contains(restoreLog))
        #expect(try await executor.restore(second).items[0].outcome == .restored)
    }

    /// 放回之后又清理了一次：只有后来那条能放回。放回过的又被人挪进废纸篓、没有别的记录负责时，以现状为准
    @Test func latestRecordOwnsTheItem() async throws {
        let first = try await trashed()
        #expect(try await executor.restore(first).items[0].outcome == .restored)
        try move("\(Self.root)/update.abc", ".Trash/" + first.moves[0].trashName)
        #expect(try CleanHistory.load(from: fake.home).entry(first.id)?.recovery == .possible)
        #expect(try CleanHistory.load(from: fake.home).entry(first.id)?.wasRestored == true)
        try move(".Trash/" + first.moves[0].trashName, "\(Self.root)/update.abc")

        let items = try await fake.scanner().scan("shipit-vscode").items
        #expect(try await executor.run(items, mode: .real).items.map(\.outcome) == [.trashed])
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.entry(first.id)?.recovery == .superseded)
        #expect(history.batches.flatMap(\.entries).filter(\.canRestore).count == 1)
    }

    /// 在第 `days` 天跑一批不相干的清理，顺带触发清旧日志
    private func cleanSomethingElse(onDay days: Double) async throws {
        try fake.file("Library/Caches/pip/http/x")
        let environment = fake.environment(hoursLater: days * 24)
        let items = try await CleanScanner(environment: environment).scan("pip-http").items
        #expect(try await CleanExecutor(environment: environment).run(items, mode: .real).items.map(\.outcome) == [.deleted])
    }

    /// 清理、放回两轮之后又被挪进废纸篓：最后一次负责放回，过期也不能清掉它的记录
    @Test func restoredTwiceThenTrashedAgain() async throws {
        let first = try await trashed()
        #expect(try await executor.restore(first).items[0].outcome == .restored)
        let second = try await trashed()
        #expect(try await executor.restore(second).items[0].outcome == .restored)
        try move("\(Self.root)/update.abc", ".Trash/" + second.moves[0].trashName)

        try await cleanSomethingElse(onDay: 100)
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.entry(first.id)?.recovery == .superseded && history.entry(second.id)?.recovery == .possible)
        #expect(try await executor.restore(first).items[0].outcome == .skipped)
        #expect(try await executor.restore(second).items[0].outcome == .restored)
        #expect(exists("\(Self.root)/update.abc/x"))
    }

    /// 放回过的又被挪进废纸篓，这时偏偏看不到废纸篓：不能当成还在原处，记录要留到看得清为止
    @Test func unreadableTrashKeepsTheLog() async throws {
        let entry = try await trashed()
        #expect(try await executor.restore(entry).items[0].outcome == .restored)
        try move("\(Self.root)/update.abc", ".Trash/" + entry.moves[0].trashName)
        chmod(fake.path(".Trash"), 0)
        defer { chmod(fake.path(".Trash"), 0o700) }
        #expect(try CleanHistory.load(from: fake.home).entry(entry.id)?.recovery == .unknown)
        let before = Set(try logNames())
        try await cleanSomethingElse(onDay: 100)
        #expect(try before.isSubset(of: logNames()))
        chmod(fake.path(".Trash"), 0o700)
        #expect(try await executor.restore(entry).items[0].outcome == .restored)
    }

    /// 上次放回的结果没记下来，之后这一组多了成员又清理了一次：旧记录不能绕过新的一组单独放回。
    /// 时钟往回跳过也一样，先后看批次号
    @Test(arguments: [false, true], [60.0, 50]) func olderRecordCannotBypassTheLargerGroup(_ isMemberMissing: Bool, _ hoursLater: Double) async throws {
        for path in ["caches/8.1", "caches/9.1"] { try fake.file(".gradle/\(path)/x") }
        try fake.text("Work/a/gradle/wrapper/gradle-wrapper.properties", "distributionUrl=https\\://services.gradle.org/distributions/gradle-9.1-all.zip\n")
        func clean(_ hoursLater: Double) async throws -> CleanHistory.Entry {
            let environment = fake.environment(hoursLater: hoursLater)
            let items = try await CleanScanner(environment: environment).scan("gradle-unused").items.filter { $0.state == .ready }
            #expect(try await CleanExecutor(environment: environment).run(items, mode: .real).items.map(\.outcome) == [.trashed])
            return try latestCleaning()
        }
        let first = try await clean(55)
        let home = fake.home
        var limited = executor
        limited.makeLog = { LimitedLog(file: try AppFolder(creatingIn: home).newLog(at: $0), limit: 2) }
        #expect(try await limited.restore(first).logFailed)

        try fake.file(".gradle/daemon/8.1/x")
        let second = try await clean(hoursLater)
        #expect(second.batch != first.batch && first.moves.count == 1 && second.moves.count == 2)
        if isMemberMissing { try move(".Trash/" + second.moves[1].trashName, "aside") }

        let history = try CleanHistory.load(from: fake.home)
        #expect(history.entry(first.id)?.recovery == .superseded)
        #expect(history.entry(second.id)?.recovery == (isMemberMissing ? .lost : .possible))
        #expect(try await executor.restore(first).items[0].outcome == .skipped)
        #expect(!exists(".gradle/caches/8.1"))
        #expect(try await executor.restore(second).items[0].outcome == (isMemberMissing ? .skipped : .restored))
        #expect(exists(".gradle/caches/8.1") == !isMemberMissing)
    }

    /// 同一个东西清理过两次，放回记录被改成指向更晚的那次：还没清理就先放回，说不通
    @Test func restoreCannotPredateItsSource() async throws {
        let first = try await trashed()
        #expect(try await executor.restore(first).items[0].outcome == .restored)
        let restoreLog = try #require(try CleanHistory.load(from: fake.home).batches.first { $0.kind == .restore }?.id)
        let second = try await trashed()
        #expect(first.moves == second.moves)
        let path = Self.logs + "/" + restoreLog
        let text = try String(contentsOfFile: fake.path(path), encoding: .utf8)
        try fake.text(path, text.replacing(first.batch, with: second.batch))
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.damaged == [restoreLog] && history.entry(second.id)?.wasRestored == false)
    }

    /// 有日志一时读不出来，就不知道用到了几号。这时不开始，免得撞号之后两份都作废。
    /// 更早的日志过期清掉之后，光数剩下几份是猜不出来的
    @Test func unreadableLogStopsNewBatches() async throws {
        try await cleanSomethingElse(onDay: 3)
        let environment = fake.environment(hoursLater: 24 * 100)
        let items = try await CleanScanner(environment: environment).scan("shipit-vscode").items
        #expect(try await CleanExecutor(environment: environment).run(items, mode: .real).items.map(\.outcome) == [.trashed])
        let entry = try latestCleaning()
        #expect(try logNames() == [entry.batch])

        let path = fake.path(Self.logs + "/" + entry.batch)
        chmod(path, 0)
        try fake.file("Library/Caches/pip/http/x")
        let others = try await CleanScanner(environment: environment).scan("pip-http").items
        await #expect(throws: CleanExecutor.StartError.logUnavailable) { try await CleanExecutor(environment: environment).run(others, mode: .real) }
        #expect(exists("Library/Caches/pip/http/x"))
        #expect(try logNames() == [entry.batch])
        chmod(path, 0o600)
        #expect(try await executor.restore(entry).items[0].outcome == .restored)
    }

    /// 日志后面坏了，批次号也算用过：修好之后，新旧两份都还能用
    @Test func damagedLogKeepsItsNumber() async throws {
        let first = try await trashed(), path = Self.logs + "/" + first.batch
        let text = try String(contentsOfFile: fake.path(path), encoding: .utf8)
        try fake.text(path, text + "坏的一行\n")
        #expect(try CleanHistory.load(from: fake.home).damaged == [first.batch])
        try fake.file("\(Self.root)/update.new/x")
        let second = try await trashed()
        try fake.text(path, text)
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.damaged.isEmpty && history.entry(first.id)?.canRestore == true && history.entry(second.id)?.canRestore == true)
    }

    /// 计划那一行读不懂，就说不清用了几号，不开始；一行都没写完的还没动过手，不影响
    @Test(arguments: [("坏的一行\n", true), (#"{"event":"plan""#, false), ("", false)]) func unknownNumberStopsNewBatches(_ text: String, stops: Bool) async throws {
        try fake.directory(Self.logs)
        try fake.text(Self.logs + "/2027-01-01-000000-abcdef01.jsonl", text)
        let items = try await fake.scanner().scan("shipit-vscode").items
        if stops {
            await #expect(throws: CleanExecutor.StartError.logUnavailable) { try await executor.run(items, mode: .real) }
            #expect(exists("\(Self.root)/update.abc/x"))
        } else {
            #expect(try await executor.run(items, mode: .real).items.map(\.outcome) == [.trashed])
        }
    }

    /// 两个更新包互为硬链接，分两次清理：是两个名称，各自都要能放回
    @Test func hardLinkedNamesAreRestoredSeparately() async throws {
        let root = "Library/Caches/com.google.GeminiMacOS/Updates"
        try fake.file("\(root)/A.zip")
        try FileManager.default.linkItem(atPath: fake.path("\(root)/A.zip"), toPath: fake.path("\(root)/B.zip"))
        var entries: [CleanHistory.Entry] = []
        for name in ["A.zip", "B.zip"] {
            let items = try await fake.scanner().scan("gemini-update").items.filter { $0.name == name }
            #expect(try await executor.run(items, mode: .real).items.map(\.outcome) == [.trashed])
            entries.append(try latestCleaning())
        }
        #expect(entries[0].moves[0].id == entries[1].moves[0].id)
        for entry in entries { #expect(try await executor.restore(entry).items[0].outcome == .restored) }
        #expect(exists("\(root)/A.zip") && exists("\(root)/B.zip"))
    }

    /// 还没开始就取消了：不能说成“清理记录写不进去”
    @Test func cancellingWhileReadingHistoryIsNotAnError() async throws {
        let items = try await fake.scanner().scan("shipit-vscode").items
        // 条目很多时，列目录会中途检查取消
        for index in 0..<1100 { try fake.file("\(Self.logs)/x\(index)", bytes: 0) }
        let running = Task { [executor] in
            while !Task.isCancelled { await Task.yield() }
            return try await executor.run(items, mode: .real)
        }
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(exists("\(Self.root)/update.abc/x"))
    }

    /// 批次号重复时说不清先后：都不认，也都不清
    @Test func repeatedSequenceIsDamaged() async throws {
        let entry = try await trashed()
        #expect(try await executor.restore(entry).items[0].outcome == .restored)
        let restoreLog = try #require(try CleanHistory.load(from: fake.home).batches.first { $0.kind == .restore }?.id)
        let second = try await trashed()
        let path = Self.logs + "/" + second.batch
        let text = try String(contentsOfFile: fake.path(path), encoding: .utf8)
        #expect(text.contains(#""sequence":3"#))
        try fake.text(path, text.replacing(#""sequence":3"#, with: #""sequence":2"#))
        #expect(try Set(CleanHistory.load(from: fake.home).damaged).isSuperset(of: [restoreLog, second.batch]))
        // 作废的号也不能再用，否则新的一批跟着作废
        try fake.file("Library/Caches/com.microsoft.VSCode.ShipIt/update.new/x")
        let third = try await trashed()
        #expect(third.item.name == "update.new" && third.canRestore)
    }

    /// 移过去之后核对时，有读不到的就是核对失败；指向自己内部的绝对链接不算
    @Test func movedContentsMustBeFullyReadable() throws {
        try fake.file("a/item/sub/x")
        try fake.link("a/item/inside", to: fake.path("a/item/sub/x"))
        let manifest = try fake.inspect("a/item")
        #expect(manifest.issues.isEmpty)
        try move("a/item", "moved")
        let inspector = TreeInspector(home: fake.home, policy: PathPolicy(), userID: getuid())
        func contents() throws -> [ManifestEntry] { try inspector.contents(of: fake.home.handle.openChild("moved"), movedFrom: RelativePath("a/item")) }
        #expect(try contents() == Array(manifest.entries.dropFirst()))
        chmod(fake.path("moved/sub"), 0)
        defer { chmod(fake.path("moved/sub"), 0o755) }
        #expect(throws: TreeInspector.Rejection.self) { try contents() }
    }

    private struct LimitedLog: AuditSink {
        let file: AuditLogFile
        let count = Counter()
        let limit: Int
        final class Counter: @unchecked Sendable { var lines = 0 }
        func append(_ line: AuditLine) throws {
            guard count.lines < limit else { throw POSIXError(.ENOSPC) }
            count.lines += 1
            try file.append(line)
        }
    }

    /// 已经放回，但结果没记下来：要告诉用户，重新打开后也不能再放一次
    @Test(arguments: [2, 3]) func restoreReportsLogFailure(_ lines: Int) async throws {
        let entry = try await trashed()
        let home = fake.home
        var limited = executor
        limited.makeLog = { LimitedLog(file: try AppFolder(creatingIn: home).newLog(at: $0), limit: lines) }
        let report = try await limited.restore(entry)
        #expect(report.items[0].outcome == .restored && report.logFailed)
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.batches.count == 2 && history.damaged.isEmpty)
        #expect(history.entry(entry.id)?.isRestored == true)
        #expect(history.batches.flatMap(\.entries).filter(\.canRestore).isEmpty)
        #expect(try await executor.restore(entry).items[0].message == "已经在原处了")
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
        let result = try await executor.restore(entry).items[0]
        #expect(result.outcome == .skipped && result.message != nil)
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)
    }

    /// 日志只是数据：改了里面的位置，也不能把东西放到别处，连看都不去看
    @Test(arguments: [
        "~/Library/Caches/com.microsoft.VSCode.ShipIt/unrelated", "~/Library/Caches/com.microsoft.VSCode.ShipIt/update.other", "~/.ssh/sentinel",
        "~/Documents/x", "~/Library/Caches/com.microsoft.VSCode.ShipIt", "~/Library/Caches/com.microsoft.VSCode.ShipIt/../x",
        "~/Library/LaunchAgents/x", "/etc/x", "Library/Caches/com.microsoft.VSCode.ShipIt/x", "~/Library/Caches/com.microsoft.VSCode.ShipIt/.git",
    ], ["everywhere", "result", "interrupted"]) func tamperedLogCannotChooseDestination(_ path: String, part: String) async throws {
        let entry = try await trashed()
        for folder in ["Documents", "Library/LaunchAgents", ".ssh"] { try fake.directory(folder) }
        try rewriteLog { lines in
            (part == "interrupted" ? Array(lines[..<2]) : lines).map {
                part == "result" && !$0.contains(#""event":"result""#) ? $0 : $0.replacing("~/\(Self.root)/update.abc", with: path)
            }
        }
        let before = fake.contents().filter { !$0.key.contains("iCleaner") }
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.batches.isEmpty && history.damaged.count == 1)
        #expect(try await executor.restore(entry).items[0].outcome == .skipped)
        #expect(fake.contents().filter { !$0.key.contains("iCleaner") } == before)
    }

    /// 顺序、次数或内容对不上的日志，整份不认
    @Test(arguments: ["noStart", "twoResults", "afterFinish", "otherTrashName", "wrongAction", "wrongName", "noFinishBeforeNext", "renamedFile"])
    func contradictoryLogIsDamaged(_ problem: String) async throws {
        let entry = try await trashed()
        #expect(try CleanHistory.load(from: fake.home).damaged.isEmpty)
        let trashName = entry.moves[0].trashName
        if problem == "renamedFile" {
            try move(Self.logs + "/" + logNames()[0], Self.logs + "/2020-01-01-120000-abcdef01.jsonl")
        } else {
            try rewriteLog { lines in
                switch problem {
                case "noStart": [lines[0], lines[2], lines[3]]
                case "twoResults": [lines[0], lines[1], lines[2], lines[2], lines[3]]
                case "afterFinish": [lines[0], lines[3], lines[1], lines[2]]
                case "otherTrashName": [lines[0], lines[1], lines[2].replacing(trashName, with: "other"), lines[3]]
                case "wrongAction": lines.map { $0.replacing(#""action":"trash""#, with: #""action":"delete""#) }
                case "wrongName": lines.map { $0.replacing(#""name":"update.abc""#, with: #""name":"update.x""#) }
                default: [lines[0], lines[1], lines[3]]
                }
            }
        }
        let history = try CleanHistory.load(from: fake.home)
        #expect(history.batches.isEmpty && history.damaged.count == 1)
    }

    /// 每条规则实际列出来的名称和位置，都要能通过日志的核对，否则清完就放不回来
    @Test func everyRealItemPassesLogCheck() async throws {
        for path in ["2026.10.01-aaa", "2026.10.16-bbb", ".2026.10.02-ccc"] { try fake.program(".local/share/cursor-agent/versions/\(path)/cursor-agent") }
        for version in ["0.1.1", "0.1.2"] { try fake.program(".grok/downloads/grok-\(version)-macos-aarch64") }
        for path in ["caches/8.1", "daemon/8.1", "wrapper/dists/gradle-8.1-bin", "caches/modules-2", "caches/build-cache-1"] { try fake.file(".gradle/\(path)/x") }
        for hash in ["a", "b", "c"] { try fake.file("Library/Application Support/Code/CachedData/\(String(repeating: hash, count: 40))/x") }
        try fake.file("Library/Application Support/TDAppDesktop/users/123/Code Cache/x")
        try fake.file("Library/Caches/pip/http/x")
        try fake.file(".npm/_npx/0123456789abcdef/x")
        try fake.file(".local/bin/agy.1.old")
        _ = try await trashedGroup()
        let items = try await fake.scanner().scan().results.filter { $0.rule.action != .reportOnly }.flatMap(\.items).filter { !$0.paths.isEmpty }
        #expect(Set(items.map(\.ruleID)).isSuperset(of: [
            "cursor-agent-versions", "grok-versions", "gradle-unused", "gradle-in-use", "vscode-code-cache", "tencent-docs-user-cache", "pip-http", "npx-cache", "agy-old", "claude-cli-versions",
        ]))
        for item in items { #expect(AuditLine.Item(item).targets == item.paths, "\(item.id)") }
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
        #expect(found.message?.contains(moved ? "都在废纸篓里" : "都在原处") == true)
        #expect(try await executor.restore(found).items[0].outcome == (moved ? .restored : .skipped))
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

    /// 只清确实是自己写的、确实过期的、已经不能用来放回的日志
    @Test func onlyOwnExpiredLogsAreDiscarded() async throws {
        let entry = try await trashed()
        try FileManager.default.removeItem(atPath: fake.path(".Trash/" + entry.moves[0].trashName))
        let own = try logNames()[0]
        // 名字像旧日志，但内容不是；或者内容是真的，文件名的时间对不上
        let others = ["2020-01-01-120000-abcdef01.jsonl", "2020-01-01-120000-abcdef01.jsonl.bak", "2020-13-01-000000-abcdef01.jsonl", "notes.txt"]
        for name in others { try fake.text(Self.logs + "/" + name, "x") }
        let copied = "2020-01-02-120000-abcdef01.jsonl"
        try FileManager.default.copyItem(atPath: fake.path(Self.logs + "/" + own), toPath: fake.path(Self.logs + "/" + copied))

        func run(daysLater: Double) async throws {
            try fake.file("Library/Caches/pip/http/x")
            let environment = fake.environment(hoursLater: daysLater * 24)
            let items = try await CleanScanner(environment: environment).scan("pip-http").items
            #expect(try await CleanExecutor(environment: environment).run(items, mode: .real).items.map(\.outcome) == [.deleted])
        }
        try await run(daysLater: 80)
        #expect(try Set(logNames()).isSuperset(of: others + [copied, own]))
        try await run(daysLater: 100)
        let left = Set(try logNames())
        #expect(left.isSuperset(of: others + [copied]) && !left.contains(own))
    }

    /// 文件名是旧的，但文件是刚写的：时间说不通，留着
    @Test func recentlyWrittenLogIsKept() async throws {
        _ = try await trashed()
        let name = try logNames()[0]
        let data = try Data(contentsOf: URL(filePath: fake.path(Self.logs + "/" + name)))
        #expect(CleanHistory.isLog(name, data))
        let old = "2020-01-01-120000-abcdef01.jsonl"
        let text = String(decoding: data, as: UTF8.self).replacing(try Regex(#""time":"[^"]*""#), with: #""time":"2020-01-01T12:00:00Z""#)
        #expect(CleanHistory.isLog(old, Data(text.utf8)))
        try fake.text(Self.logs + "/" + old, text)
        try AppFolder(creatingIn: fake.home).discardOldLogs([name, old], now: .now)
        #expect(try Set(logNames()) == [name, old])
    }

    /// 没能开始的批次，什么都不该删
    @Test func nothingIsDiscardedWhenLogIsUnavailable() async throws {
        let entry = try await trashed()
        var broken = CleanExecutor(environment: fake.environment(hoursLater: 24 * 100))
        broken.makeLog = { _ in throw POSIXError(.ENOSPC) }
        await #expect(throws: CleanExecutor.StartError.logUnavailable) { try await broken.restore(entry) }
        #expect(try logNames().count == 1)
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
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: fake.path("Library/Application Support/iCleaner"))) == ["config.json", "config.lock"])
    }

    /// 同时保存很多条，报告成功的一条都不能少
    @Test func concurrentChangesAreAllKept() async throws {
        let fake = try FakeHome()
        try fake.directory("Library/Application Support")
        let home = fake.home
        let paths = try (0..<24).map { try RelativePath("opt/keep-\($0)") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for path in paths { group.addTask { try RuleConfig.keep([path], in: home) } }
            try await group.waitForAll()
        }
        let kept = try RuleConfig.load(from: home).get().keepPaths
        #expect(Set(kept) == Set(paths))
    }

    /// 锁文件还不存在时很多人同时来：每个都要拿得到，而且锁的是同一个文件。
    /// 只试一次碰不出问题，所以换新目录重复很多轮
    @Test func lockSurvivesConcurrentCreation() throws {
        let fake = try FakeHome()
        for round in 0..<200 {
            try fake.directory("locks/\(round)")
            let folder = try fake.home.handle.openDescendant(["locks", "\(round)"])
            let busy = NSLock(), failures = Counter(), overlaps = Counter()
            DispatchQueue.concurrentPerform(iterations: 16) { _ in
                do {
                    let lock = try folder.lockFile("x.lock", waits: true)
                    // 真的互斥时，这里永远没人占着
                    if lock != nil, busy.try() { usleep(10); busy.unlock() } else { overlaps.add() }
                    withExtendedLifetime(lock) {}
                } catch {
                    failures.add()
                }
            }
            #expect(failures.value == 0 && overlaps.value == 0, "第 \(round) 轮")
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    /// 写进去的自己一定要读得回来；放不下就不改
    @Test func configNeverOutgrowsItsLimit() throws {
        let fake = try FakeHome()
        let paths = (0..<1000).map { "~/opt/" + String(repeating: "x", count: 50) + "\($0)" }
        try fake.config(#"{"version":1,"keepPaths":["# + paths.map { "\"\($0)\"" }.joined(separator: ",") + "]}")
        try RuleConfig.keep([RelativePath("opt/one-more")], in: fake.home)
        #expect(try RuleConfig.load(from: fake.home).get().keepPaths.count == 1001)

        let before = try RuleConfig.load(from: fake.home).get()
        let many = try (0..<200).map { try RelativePath("opt/" + String(repeating: "y", count: 50) + "\($0)") }
        #expect(throws: RuleConfig.Invalid.tooLarge) { try RuleConfig.keep(many, in: fake.home) }
        #expect(try RuleConfig.load(from: fake.home).get() == before)
    }
}
