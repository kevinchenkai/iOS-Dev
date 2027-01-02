import Darwin
import Foundation
@testable import CleanCore

/// 临时目录里的假主目录，测试结束后自动清理。所有测试只在这里面造文件。
final class FakeHome: Sendable {
    let url: URL
    let home: HomeDirectory

    init() throws {
        let created = FileManager.default.temporaryDirectory.appending(path: "icleaner-tests-\(UUID().uuidString)/home")
        try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
        home = try HomeDirectory(path: created.path)
        // 临时目录 /var 是指向 /private/var 的链接，统一用解析后的路径
        url = URL(filePath: home.path, directoryHint: .isDirectory)
    }

    deinit {
        let base = url.deletingLastPathComponent()
        precondition(base.lastPathComponent.hasPrefix("icleaner-tests-"))
        try? FileManager.default.removeItem(at: base)
    }

    /// 主目录之外、但仍在临时目录里的位置，用来放“不该被碰到”的哨兵
    var outside: URL { url.deletingLastPathComponent().appending(path: "outside") }

    func path(_ relative: String) -> String { url.path + "/" + relative }

    func directory(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
    }

    func file(_ relative: String, bytes: Int = 4096) throws {
        try directory((relative as NSString).deletingLastPathComponent)
        try Data(repeating: 7, count: bytes).write(to: URL(filePath: path(relative)))
    }

    /// 能启动的程序：有执行权限
    func program(_ relative: String, bytes: Int = 4096) throws {
        try file(relative, bytes: bytes)
        chmod(path(relative), 0o755)
    }

    func text(_ relative: String, _ content: String) throws {
        try directory((relative as NSString).deletingLastPathComponent)
        try Data(content.utf8).write(to: URL(filePath: path(relative)))
    }

    func link(_ relative: String, to target: String) throws {
        try directory((relative as NSString).deletingLastPathComponent)
        try FileManager.default.createSymbolicLink(atPath: path(relative), withDestinationPath: target)
    }

    func inspect(_ relative: String, expecting kind: FileNode.Kind = .directory, policy: PathPolicy = PathPolicy(), userID: UInt32 = getuid()) throws -> TreeManifest {
        try TreeInspector(home: home, policy: policy, userID: userID).inspect(RelativePath(relative), expecting: kind)
    }

    /// 默认把“现在”拨到两天后，让刚造的文件都满足静置时间
    func scanner(
        processes: [RunningProcess] = [], processesComplete: Bool = true,
        hoursLater: Double = 48
    ) -> CleanScanner {
        CleanScanner(environment: environment(processes: processes, processesComplete: processesComplete, hoursLater: hoursLater))
    }

    func environment(processes: [RunningProcess] = [], processesComplete: Bool = true, hoursLater: Double = 48) -> CleanScanner.Environment {
        .init(
            home: home,
            launcherDirectories: [path(".local/bin"), path(".grok/bin")],
            processes: FakeProcesses(result: ProcessSnapshot(processes: processes, isComplete: processesComplete)),
            now: { Date().addingTimeInterval(hoursLater * 3600) }
        )
    }

    /// 整个假主目录里每个条目的身份和内容摘要，用来确认“什么都没变”。不含读取不到的时间差异
    func contents() -> [String: String] {
        var found: [String: String] = [:]
        let base = url.deletingLastPathComponent().path
        for case let name as String in FileManager.default.enumerator(atPath: base)! {
            var st = stat()
            lstat(base + "/" + name, &st)
            let type = st.st_mode & S_IFMT
            let data = type == S_IFREG ? (FileManager.default.contents(atPath: base + "/" + name) ?? Data()) : Data()
            let target = type == S_IFLNK ? (try? FileManager.default.destinationOfSymbolicLink(atPath: base + "/" + name)) ?? "" : ""
            found[name] = "\(type) \(st.st_ino) \(data.hashValue) \(target)"
        }
        return found
    }

    func config(_ json: String) throws {
        try directory("Library/Application Support/iCleaner")
        try Data(json.utf8).write(to: URL(filePath: path("Library/Application Support/iCleaner/config.json")))
    }
}

struct FakeProcesses: ProcessProvider {
    let result: ProcessSnapshot
    func snapshot() -> ProcessSnapshot { result }
}

/// 中途可以换掉的进程列表
final class ChangingProcesses: ProcessProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [RunningProcess] = []
    private var action: (() -> Void)?
    func set(_ processes: [RunningProcess]) { lock.withLock { self.processes = processes } }
    /// 下一次读取进程时先做这件事，只做一次
    func onNextSnapshot(_ action: @escaping () -> Void) { lock.withLock { self.action = action } }
    func snapshot() -> ProcessSnapshot {
        let (processes, action) = lock.withLock { defer { self.action = nil }; return (self.processes, self.action) }
        action?()
        return ProcessSnapshot(processes: processes, isComplete: true)
    }
}

extension CleanScanner {
    func scan(_ ruleID: String) async throws -> RuleResult {
        try await scan(rules: RuleCatalog.all.filter { $0.id == ruleID }).results[0]
    }
}

extension RuleResult {
    subscript(name: String) -> ScanItem? { items.first { $0.name == name } }
    func names(_ state: ItemState) -> Set<String> { Set(items.filter { $0.state == state }.map(\.name)) }
}

extension ScanItem {
    var codes: Set<BlockReason.Code> { Set(reasons.map(\.code)) }
}

func rejection(_ body: () throws -> Void) -> BlockReason.Code? {
    do { try body(); return nil } catch { return (error as? TreeInspector.Rejection)?.reason.code }
}
