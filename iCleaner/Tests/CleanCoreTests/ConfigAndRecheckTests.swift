import Darwin
import Foundation
import Testing
@testable import CleanCore

@Suite struct ConfigTests {
    private func parse(_ json: String) -> RuleConfig.Invalid? {
        do { _ = try RuleConfig(json: Data(json.utf8)); return nil } catch { return error }
    }

    @Test func acceptsNarrowing() {
        #expect(parse(#"{"version":1}"#) == nil)
        // 内容里的冒号、引号和反斜杠不能数成字段
        #expect(parse(#"{ "version" : 1, "keepPaths": ["~/a\":b", "~/c\\", "~/d: e"] }"#) == nil)
        #expect(parse(#"{"version":1,"disabledRules":["pip-http"],"keepLatest":{"claude-cli-versions":4},"minIdleHours":{"npm-cacache":5},"keepPaths":["~/Library/Caches/foo"]}"#) == nil)
    }

    @Test(arguments: [
        (#"[]"#, RuleConfig.Invalid.malformed("不是 JSON 对象")),
        (#"{"version":2}"#, .malformed("version 必须是 1")),
        (#"{"version":1,"roots":["~/Work"]}"#, .unknownField("roots")),
        (#"{"version":1,"disabledRules":["nope"]}"#, .unknownRule("nope")),
        (#"{"version":1,"keepLatest":{"claude-cli-versions":1}}"#, .loosens("claude-cli-versions")),
        (#"{"version":1,"minIdleHours":{"claude-cli-versions":0}}"#, .loosens("claude-cli-versions")),
        (#"{"version":1,"minIdleHours":{"claude-cli-versions":-5}}"#, .loosens("claude-cli-versions")),
        (#"{"version":1,"minIdleHours":{"nope":5}}"#, .unknownRule("nope")),
        // 不起作用的设置要报错，不能让人以为生效了
        (#"{"version":1,"keepLatest":{"npm-cacache":5}}"#, .notApplicable("npm-cacache")),
        (#"{"version":1,"minIdleHours":{"android-avd":5}}"#, .notApplicable("android-avd")),
        (#"{"version":1,"keepPaths":["/etc"]}"#, .badPath("/etc")),
        (#"{"version":1,"keepPaths":["~/../x"]}"#, .badPath("~/../x")),
        (#"{"version":1,"keepPaths":"~/x"}"#, .malformed("keepPaths 类型不对")),
        // 系统解析时会悄悄丢掉重复的字段，丢的可能正是要保留的
        (#"{"version":1,"keepPaths":[],"keepPaths":["~/.npm/_cacache"]}"#, .malformed("有重复的字段")),
        (#"{"version":1,"keepPaths":["~/.npm/_cacache"],"keepPath\u0073" : []}"#, .malformed("有重复的字段")),
        (#"{"version":1,"minIdleHours":{"npm-cacache":900,"npm-cacache":5}}"#, .malformed("有重复的字段")),
        (#"{"version":true}"#, .malformed("version 必须是 1")),
        (#"{"version":1,"minIdleHours":{"npm-cacache":true}}"#, .malformed("minIdleHours 类型不对")),
        (#"{"version":1,"minIdleHours":{"npm-cacache":5.5}}"#, .malformed("minIdleHours 类型不对")),
    ])
    func rejectsLooseningAndUnknown(_ json: String, expected: RuleConfig.Invalid) {
        #expect(parse(json) == expected)
    }

    @Test func invalidConfigStopsCleaning() async throws {
        let fake = try FakeHome()
        try fake.file(".npm/_cacache/x")
        #expect(try await fake.scanner().scan("npm-cacache").names(.ready) == ["_cacache"])

        try fake.config(#"{"version":1,"oops":true}"#)
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.configInvalid])

        try fake.config(#"{"version":1,"keepPaths":["~/.npm/_cacache"]}"#)
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.userKept])
        try fake.config(#"{"version":1,"keepPaths":[],"keepPaths":["~/.npm/_cacache"]}"#)
        #expect(try await fake.scanner().scan("npm-cacache")["_cacache"]?.codes == [.configInvalid])

        // 配置文件是链接时也不采用
        let path = fake.path("Library/Application Support/iCleaner/config.json")
        try FileManager.default.moveItem(atPath: path, toPath: path + ".real")
        try fake.link("Library/Application Support/iCleaner/config.json", to: path + ".real")
        #expect(try await fake.scanner().scan().configProblem == .unreadable)
    }

    @Test func narrowingTakesEffect() async throws {
        let fake = try FakeHome()
        let hash = String(repeating: "0", count: 64)
        try fake.file("Library/Caches/Homebrew/downloads/\(hash)--a")
        try fake.file("Library/Caches/Homebrew/downloads/\(hash)--b")
        try fake.file("Library/Caches/pip/http/x")
        try fake.file(".npm/_cacache/x")
        try fake.config(#"{"version":1,"disabledRules":["pip-http"],"minIdleHours":{"npm-cacache":72},"keepPaths":["~/Library/Caches/Homebrew/downloads/\#(hash)--B"]}"#)
        let report = try await fake.scanner().scan()
        #expect(report.readyItems.map(\.id) == ["homebrew-downloads/\(hash)--a"])
        #expect(report.results.first { $0.id == "pip-http" }?.access == .disabled)
        #expect(report.results.first { $0.id == "homebrew-downloads" }?["\(hash)--b"]?.codes == [.userKept])
        #expect(report.results.first { $0.id == "npm-cacache" }?["_cacache"]?.codes == [.changedRecently])
    }
}

@Suite struct RecheckTests {
    let fake: FakeHome
    init() throws {
        fake = try FakeHome()
        for name in ["a", "b/c", "b/d"] { try fake.file(".npm/_cacache/\(name)") }
    }

    private func approve() async throws -> [ScanItem] {
        let items = try await fake.scanner().scan().readyItems
        #expect(items.count == 1)
        return items
    }

    @Test func unchangedPasses() async throws {
        #expect(try await fake.scanner().recheck(approve()).isEmpty)
    }

    enum Change: CaseIterable { case added, deleted, rewritten, replaced, permissions, wholeTreeReplaced, becameLink, gone }

    @Test(arguments: Change.allCases) func anyChangeIsDetected(_ change: Change) async throws {
        let approved = try await approve()
        let root = fake.path(".npm/_cacache"), files = FileManager.default
        switch change {
        case .added: try fake.file(".npm/_cacache/b/new", bytes: 0)
        case .deleted: try files.removeItem(atPath: root + "/b/d")
        case .rewritten:
            // 内容大小不变，修改时间也改回去
            var st = stat()
            lstat(root + "/a", &st)
            let handle = try FileHandle(forWritingTo: URL(filePath: root + "/a"))
            try handle.write(contentsOf: Data([1, 2, 3]))
            try handle.close()
            let times = [st.st_atimespec, st.st_mtimespec]
            utimensat(AT_FDCWD, root + "/a", times, 0)
        case .replaced:
            try fake.file("other")
            try files.removeItem(atPath: root + "/a")
            try files.moveItem(atPath: fake.path("other"), toPath: root + "/a")
        case .permissions: chmod(root + "/a", 0o600)
        case .wholeTreeReplaced:
            try files.moveItem(atPath: root, toPath: root + "-old")
            try files.copyItem(atPath: root + "-old", toPath: root)
        case .becameLink:
            try files.moveItem(atPath: root, toPath: root + "-old")
            try fake.link(".npm/_cacache", to: root + "-old")
        case .gone: try files.removeItem(atPath: root)
        }
        #expect(try await fake.scanner().recheck(approved).count == 1)
    }

    /// 上级目录被换掉时，路径相同也不是原来的对象
    @Test func replacedParentChangesAncestors() throws {
        let before = try fake.inspect(".npm/_cacache")
        #expect(before.ancestors.count == 2)
        let files = FileManager.default
        try files.moveItem(atPath: fake.path(".npm"), toPath: fake.path("old"))
        try fake.directory(".npm")
        try files.moveItem(atPath: fake.path("old/_cacache"), toPath: fake.path(".npm/_cacache"))
        let after = try fake.inspect(".npm/_cacache")
        #expect(after.ancestors[0] == before.ancestors[0])
        #expect(after.ancestors[1] != before.ancestors[1])
        #expect(!after.hasSameContents(as: before))
    }

    @Test func toolStartedAfterScanIsDetected() async throws {
        let approved = try await approve()
        let npm = RunningProcess(id: 9, path: "/opt/homebrew/bin/node", arguments: ["npm install"])
        #expect(try await fake.scanner(processes: [npm]).recheck(approved).values.map(\.code) == [.inUse])
    }

    @Test func switchedLauncherIsDetected() async throws {
        let fake = try FakeHome()
        let root = ".local/share/cursor-agent/versions"
        for version in ["2026.10.01-aaa", "2026.10.16-bbb"] { try fake.program("\(root)/\(version)/cursor-agent") }
        try fake.link(".local/bin/agent", to: fake.path("\(root)/2026.10.16-bbb/cursor-agent"))
        let approved = try await fake.scanner().scan().readyItems
        #expect(approved.map(\.name) == ["2026.10.01-aaa"])

        try FileManager.default.removeItem(atPath: fake.path(".local/bin/agent"))
        try fake.link(".local/bin/agent", to: fake.path("\(root)/2026.10.01-aaa/cursor-agent"))
        #expect(try await fake.scanner().recheck(approved).values.map(\.code) == [.currentVersion])
    }
}

@Suite struct ScanBehaviorTests {
    @Test func scanningChangesNothing() async throws {
        let fake = try FakeHome()
        try fake.file(".npm/_cacache/a")
        try fake.file("Library/Caches/Homebrew/downloads/x")
        try fake.file(".local/share/cursor-agent/versions/.2026.01.01-abc/x")
        func state() throws -> [ManifestEntry] {
            try [".npm", "Library", ".local"].flatMap { name in
                // 直接遍历，不经过禁区判断
                var entries: [ManifestEntry] = []
                func visit(_ directory: DirectoryHandle, _ prefix: String) throws {
                    for child in try directory.entryNames() {
                        let node = try directory.metadata(child)
                        entries.append(ManifestEntry(path: prefix + child, node: node))
                        if node.kind == .directory { try visit(directory.openChild(child), prefix + child + "/") }
                    }
                }
                try visit(fake.home.handle.openChild(name), name + "/")
                return entries
            }
        }
        let before = try state()
        _ = try await fake.scanner().scan()
        #expect(try state() == before)
        #expect(before.count > 10)
    }

    @Test func jsonHidesHomePathAndMarksUnmeasured() async throws {
        let fake = try FakeHome()
        try fake.file(".npm/_cacache/a")
        try fake.file("Library/Application Support/Cursor/CachedData/\(String(repeating: "c", count: 40))/x")
        let data = try await fake.scanner().scan().json()
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains(fake.home.path))
        #expect(text.contains("~/.npm/_cacache"))

        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rules = try #require(object["rules"] as? [[String: Any]])
        let kept = try #require(rules.first { $0["id"] as? String == "cursor-code-cache" }?["items"] as? [[String: Any]])
        #expect(kept[0]["state"] as? String == "kept")
        #expect(kept[0]["allocatedBytes"] == nil)
        #expect(rules.first { $0["id"] as? String == "pip-http" }?["accessStatus"] as? String == "notFound")
    }

    @Test func cancellationIsPromptAndProducesNoResult() async throws {
        let fake = try FakeHome()
        for directory in 0..<20 {
            try fake.directory(".npm/_cacache/\(directory)")
            for file in 0..<1000 {
                close(open(fake.path(".npm/_cacache/\(directory)/\(file)"), O_CREAT | O_WRONLY, 0o600))
            }
        }
        let scanner = fake.scanner()
        let clock = ContinuousClock()
        let start = clock.now
        #expect(try await scanner.scan("npm-cacache")["_cacache"]?.fileCount == 20_000)
        let full = clock.now - start

        let task = Task { try await scanner.scan() }
        try await Task.sleep(for: full / 4)
        let cancelled = clock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - cancelled < .milliseconds(200))
    }

    /// 扫完最后一条规则才取消，也不能给出结果
    @Test func cancellingDuringLastRuleProducesNoResult() async throws {
        let fake = try FakeHome()
        try fake.file(".npm/_cacache/a")
        let rules = RuleCatalog.all.filter { $0.id == "npm-cacache" }
        let scanner = fake.scanner()
        let task = Task {
            try await scanner.scan(rules: rules) { _, _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Suite struct ProcessSnapshotTests {
    private static let other: Int32 = 999_999

    /// 本进程读取正常，另一个进程按参数给出结果
    private func snapshot(exitsLater: Bool = false, _ change: (inout ProcessCalls) -> Void = { _ in }) -> ProcessSnapshot {
        var faulty = ProcessCalls(
            userID: { _ in .success(getuid()) }, path: { _ in .success("/bin/x") }, arguments: { _ in .success(["x"]) },
            workingDirectory: { _ in .success("/") }, startedAt: { _ in .success(Date()) },
            launchPath: { _ in .success("/Applications/Old.app/Contents/Helpers/helper") }
        )
        let good = faulty
        change(&faulty)
        let bad = faulty
        var asked = 0
        return SystemProcessProvider.snapshot(of: [getpid(), Self.other], calls: ProcessCalls(
            userID: { pid in
                guard pid == Self.other else { return good.userID(pid) }
                asked += 1
                return exitsLater && asked > 1 ? .failure(POSIXError(.ESRCH)) : bad.userID(pid)
            },
            path: { $0 == Self.other ? bad.path($0) : good.path($0) },
            arguments: { $0 == Self.other ? bad.arguments($0) : good.arguments($0) },
            workingDirectory: { $0 == Self.other ? bad.workingDirectory($0) : good.workingDirectory($0) },
            startedAt: { $0 == Self.other ? bad.startedAt($0) : good.startedAt($0) },
            launchPath: { $0 == Self.other ? bad.launchPath($0) : good.launchPath($0) }
        ))
    }

    @Test(arguments: [POSIXErrorCode.EIO, .EPERM]) func unreadableProcessMeansUnknown(_ code: POSIXErrorCode) {
        let error = POSIXError(code)
        #expect(snapshot().isComplete)
        #expect(!snapshot { $0.userID = { _ in .failure(error) } }.isComplete)
        #expect(!snapshot { $0.path = { _ in .failure(error) } }.isComplete)
        #expect(!snapshot { $0.arguments = { _ in .failure(error) } }.isComplete)
        #expect(!snapshot { $0.workingDirectory = { _ in .failure(error) } }.isComplete)
        #expect(!snapshot { $0.startedAt = { _ in .failure(error) } }.isComplete)
    }

    /// 应用更新后，旧进程的程序文件没了：要说清是哪个应用的哪个进程，而且不带参数
    @Test func unreadableProcessIsNamed() async throws {
        let missing = POSIXError(.ENOENT)
        let named = snapshot { $0.path = { _ in .failure(missing) }; $0.arguments = { _ in .success(["helper", "--token=secret"]) } }
        #expect(!named.isComplete && named.unreadable == ["Old.app 的 helper（进程 999999）"])
        #expect(snapshot { $0.path = { _ in .failure(missing) }; $0.launchPath = $0.path }.unreadable == ["进程 999999"])
        #expect(snapshot().unreadable.isEmpty)

        let fake = try FakeHome()
        var environment = fake.environment()
        environment.processes = FakeProcesses(result: named)
        #expect(try await CleanScanner(environment: environment).scan().usageProblem?.contains("Old.app 的 helper（进程 999999）") == true)
        #expect(try await fake.scanner().scan().usageProblem == nil)
        environment.processes = FakeProcesses(result: ProcessSnapshot(processes: [], isComplete: false))
        #expect(try await CleanScanner(environment: environment).scan().usageProblem?.hasPrefix("读不全") == true)
    }

    /// 接口说成功，但没给出能用的目录
    @Test(arguments: ["", "relative"]) func uselessWorkingDirectoryMeansUnknown(_ directory: String) {
        #expect(!snapshot { $0.workingDirectory = { _ in .success(directory) } }.isComplete)
    }

    @Test func exitedAndForeignProcessesAreFine() {
        let gone = POSIXError(.ESRCH), failed = POSIXError(.EIO)
        #expect(snapshot { $0.userID = { _ in .failure(gone) } }.isComplete)
        #expect(snapshot { $0.path = { _ in .failure(gone) } }.isComplete)
        #expect(snapshot(exitsLater: true) { $0.arguments = { _ in .failure(failed) } }.isComplete)
        #expect(snapshot { $0.userID = { _ in .success(getuid() + 1) }; $0.path = { _ in .failure(failed) } }.isComplete)
    }

    /// 布局：个数（4 字节）、程序路径、补零、参数
    private func block(count: Int32, _ arguments: [String], terminated: Bool = true) -> ArraySlice<UInt8> {
        var bytes = withUnsafeBytes(of: count) { Array($0) } + Array("/bin/x".utf8) + [0, 0, 0]
        bytes += arguments.map { Array($0.utf8) }.joined(separator: [0])
        return (terminated ? bytes + [0] : bytes)[...]
    }

    @Test func argumentsAreReadInFullOrNotAtAll() {
        let many = (0..<400).map { "a\($0)" } + [String(repeating: "x", count: 20_000)]
        #expect(ProcessCalls.arguments(in: block(count: 401, many)) == many)
        #expect(ProcessCalls.arguments(in: block(count: 1, ["a", "SECRET=env"])) == ["a"])
        #expect(ProcessCalls.arguments(in: block(count: 3, ["a", "b"])) == nil)
        #expect(ProcessCalls.arguments(in: block(count: 2, ["a", "b"], terminated: false)) == nil)
        #expect(ProcessCalls.arguments(in: [1, 0]) == nil)
    }

    @Test func listWithoutOwnProcessIsNotTrusted() throws {
        let calls = ProcessCalls.live()
        #expect(try calls.launchPath(getpid()).get().hasPrefix("/"))
        #expect(!SystemProcessProvider.snapshot(of: nil, calls: calls).isComplete)
        #expect(!SystemProcessProvider.snapshot(of: [1], calls: calls).isComplete)
        #expect(SystemProcessProvider.snapshot(of: [1, getpid()], calls: calls).isComplete)
    }

    /// 读不全就整个重读，不把几次的结果拼在一起；三次都不全就是不全
    @Test(arguments: [(1, true, 1), (2, true, 2), (3, true, 3), (4, false, 3)]) func incompleteListIsReadAgain(_ completeAt: Int, isComplete: Bool, reads: Int) {
        var count = 0
        let snapshot = SystemProcessProvider.firstComplete {
            count += 1
            return ProcessSnapshot(processes: [RunningProcess(id: Int32(count), path: "/x")], isComplete: count == completeAt)
        }
        #expect(snapshot.isComplete == isComplete && count == reads)
        #expect(snapshot.processes.map(\.id) == [Int32(reads)])
    }

    @Test func systemProcessListIsUsable() throws {
        let snapshot = SystemProcessProvider().snapshot()
        let own = try #require(snapshot.processes.first { $0.id == getpid() })
        #expect(!own.path.isEmpty)
        #expect(!own.arguments.isEmpty)
        #expect(own.startedAt > Date().addingTimeInterval(-3600))
    }
}
