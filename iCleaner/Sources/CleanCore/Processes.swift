import Darwin
import Foundation

public struct RunningProcess: Sendable {
    public let id: Int32
    /// 可执行文件的真实路径
    public let path: String
    /// 启动参数。可能含密钥：只用于匹配，不显示、不记录。
    let arguments: [String]
    /// 当前目录，用来还原参数里的相对路径
    let workingDirectory: String
    public let startedAt: Date

    public init(id: Int32, path: String, arguments: [String] = [], workingDirectory: String = "/", startedAt: Date = .distantPast) {
        self.id = id
        self.path = path
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.startedAt = startedAt
    }

    public var name: String { (path as NSString).lastPathComponent }

    /// 是不是某个 App 的主程序或辅助进程，例如 `Claude.app`；也可以直接写进程名
    func belongs(toApp app: String) -> Bool {
        let app = normalizedName(app)
        return pathComponents(normalizedName(path)).contains(app) || normalizedName(name) == app
    }
}

public struct ProcessSnapshot: Sendable {
    public let processes: [RunningProcess]
    /// 为 false 时有进程读不出来，只能按“占用未知”处理
    public let isComplete: Bool
    /// 读不出来的是哪些，例如“Cursor.app 的 chrome_crashpad_handler（进程 123）”。只用来显示，可能为空
    let unreadable: [String]

    public init(processes: [RunningProcess], isComplete: Bool, unreadable: [String] = []) {
        self.processes = processes
        self.isComplete = isComplete
        self.unreadable = unreadable
    }
}

public protocol ProcessProvider: Sendable {
    func snapshot() -> ProcessSnapshot
}

/// 用系统接口读取进程列表，不启动外部命令
public struct SystemProcessProvider: ProcessProvider {
    public init() {}

    public func snapshot() -> ProcessSnapshot {
        Self.firstComplete { Self.snapshot(of: Self.processIDs(), calls: .live()) }
    }

    /// 正好有程序在启动时，它的参数可能一时读不到。整个列表重读，最多三次；始终读不全就按不完整返回
    static func firstComplete(_ read: () -> ProcessSnapshot) -> ProcessSnapshot {
        var snapshot = read()
        for _ in 0..<2 where !snapshot.isComplete { snapshot = read() }
        return snapshot
    }

    private static func processIDs() -> [Int32]? {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return nil }
        var pids = [Int32](repeating: 0, count: capacity + 256)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        guard count > 0, count < pids.count else { return nil }
        return pids.prefix(count).filter { $0 > 0 }
    }

    static func snapshot(of pids: [Int32]?, calls: ProcessCalls) -> ProcessSnapshot {
        var processes: [RunningProcess] = [], unreadable: [String] = []
        for pid in pids ?? [] {
            switch read(pid, calls) {
            case .process(let process): processes.append(process)
            case .exited: continue
            case .unreadable: unreadable.append(label(pid, calls))
            }
        }
        // 连自己都读不全，说明结果不可信
        let isReliable = processes.contains { $0.id == getpid() && !$0.arguments.isEmpty }
        return ProcessSnapshot(processes: processes, isComplete: isReliable && unreadable.isEmpty, unreadable: unreadable)
    }

    /// 让用户认得出是谁。只用启动时的程序路径，不用参数
    private static func label(_ pid: Int32, _ calls: ProcessCalls) -> String {
        guard let path = try? calls.launchPath(pid).get(), case let parts = pathComponents(path), let name = parts.last else { return "进程 \(pid)" }
        let app = parts.dropLast().first { normalizedName($0).hasSuffix(".app") }
        return (app.map { $0 + " 的 " } ?? "") + "\(name)（进程 \(pid)）"
    }

    private enum Outcome {
        case process(RunningProcess)
        case exited
        case unreadable
    }

    private static func read(_ pid: Int32, _ calls: ProcessCalls) -> Outcome {
        do throws(POSIXError) {
            let userID = try calls.userID(pid).get()
            // 其他用户的进程读不到详情，它们也不会使用当前用户的缓存；有路径就留着，用来判断应用是否在运行
            guard userID == getuid() else {
                return (try? calls.path(pid).get()).map { .process(RunningProcess(id: pid, path: $0)) } ?? .exited
            }
            let directory = try calls.workingDirectory(pid).get()
            // 接口说成功但没给出目录，相对路径就还原不了
            guard isAbsolutePath(directory) else { return .unreadable }
            return .process(RunningProcess(
                id: pid,
                path: try calls.path(pid).get(),
                arguments: try calls.arguments(pid).get(),
                workingDirectory: directory,
                startedAt: try calls.startedAt(pid).get()
            ))
        } catch {
            if error.code == .ESRCH { return .exited }
            // 读到一半时进程可能刚好退出，再确认一次
            if case .failure(let again) = calls.userID(pid), again.code == .ESRCH { return .exited }
            return .unreadable
        }
    }
}

/// 读取单个进程的系统调用。测试里换成假的，用来模拟读取失败。
struct ProcessCalls {
    typealias Reading<Value> = (Int32) -> Result<Value, POSIXError>

    var userID: Reading<UInt32>
    var path: Reading<String>
    var arguments: Reading<[String]>
    var workingDirectory: Reading<String>
    var startedAt: Reading<Date>
    /// 启动时的程序路径。应用更新后，旧进程的程序文件没了，`path` 读不出来，它还在
    var launchPath: Reading<String>

    static func live() -> ProcessCalls {
        let reader = ArgumentReader()
        return ProcessCalls(
            // 这个精简接口对其他用户的进程也可用，所以归属总能确认
            userID: { pid in info(pid, PROC_PIDT_SHORTBSDINFO, proc_bsdshortinfo()).map(\.pbsi_uid) },
            path: path,
            arguments: reader.read,
            workingDirectory: { pid in
                info(pid, PROC_PIDVNODEPATHINFO, proc_vnodepathinfo()).map { value in
                    withUnsafeBytes(of: value.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                }
            },
            startedAt: { pid in
                info(pid, PROC_PIDTBSDINFO, proc_bsdinfo()).map { Date(timeIntervalSince1970: Double($0.pbi_start_tvsec)) }
            },
            launchPath: reader.launchPath
        )
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private static func info<Value: BitwiseCopyable>(_ pid: Int32, _ flavor: Int32, _ empty: Value) -> Result<Value, POSIXError> {
        var value = empty
        let size = Int32(MemoryLayout<Value>.size)
        errno = 0
        guard proc_pidinfo(pid, flavor, 0, &value, size) == size else { return .failure(lastError()) }
        return .success(value)
    }

    private static func path(_ pid: Int32) -> Result<String, POSIXError> {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        errno = 0
        let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
        guard length > 0 else { return .failure(lastError()) }
        return .success(String(decoding: buffer.prefix(length), as: UTF8.self))
    }

    /// 复用一块大缓冲区
    private final class ArgumentReader {
        private var buffer: [UInt8]

        init() {
            var size: Int32 = 0
            var length = MemoryLayout<Int32>.size
            var mib = [CTL_KERN, KERN_ARGMAX]
            sysctl(&mib, 2, &size, &length, nil, 0)
            buffer = [UInt8](repeating: 0, count: max(Int(size), 1 << 20))
        }

        func read(_ pid: Int32) -> Result<[String], POSIXError> { block(pid, ProcessCalls.arguments) }

        func launchPath(_ pid: Int32) -> Result<String, POSIXError> { block(pid, ProcessCalls.launchPath) }

        private func block<Value>(_ pid: Int32, _ parse: (ArraySlice<UInt8>) -> Value?) -> Result<Value, POSIXError> {
            var mib = [CTL_KERN, KERN_PROCARGS2, pid]
            var length = buffer.count
            errno = 0
            guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0 else { return .failure(lastError()) }
            return parse(buffer.prefix(length)).map(Result.success) ?? .failure(POSIXError(.EIO))
        }
    }

    /// 参数前面的那一段，布局见 `arguments(in:)`
    static func launchPath(in bytes: ArraySlice<UInt8>) -> String? {
        let rest = bytes.dropFirst(4)
        guard let end = rest.firstIndex(of: 0), end > rest.startIndex else { return nil }
        return String(decoding: rest[..<end], as: UTF8.self)
    }

    /// 布局：参数个数、可执行文件路径、补零、各参数，后面是环境变量。
    /// 第一个参数是空字符串时会和补零混在一起，结果可能多出一条环境变量；只会多拦，而且内容从不显示或记录。
    /// 读出来的个数对不上，或最后一个没有结尾，说明内容不全，返回 nil。
    static func arguments(in bytes: ArraySlice<UInt8>) -> [String]? {
        guard bytes.count > 4 else { return nil }
        let count = bytes.prefix(4).withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard count >= 0, var index = bytes.dropFirst(4).firstIndex(of: 0) else { return nil }
        while index < bytes.endIndex, bytes[index] == 0 { index += 1 }

        var arguments: [String] = []
        while arguments.count < count {
            guard index < bytes.endIndex, let end = bytes[index...].firstIndex(of: 0) else { return nil }
            arguments.append(String(decoding: bytes[index..<end], as: UTF8.self))
            index = end + 1
        }
        return arguments
    }
}

/// 识别某个工具是否在运行。拿不准时偏向“在运行”。
public enum ToolSignature: Sendable {
    case homebrew, npm, pip, nodeGyp, playwright, puccinialin, gradle

    private static let interpreters: Set<String> = ["node", "bun", "deno", "ruby", "bash", "sh", "zsh", "dash", "env", "java"]
    /// 这些子命令启动的服务会一直挂着，用到缓存只在刚启动时；它们再去装包时会有单独的 npm 进程
    private static let npmLaunchers: Set<String> = ["exec", "x", "run", "run-script", "start"]
    private static let startupTime: TimeInterval = 10 * 60

    func matches(_ process: RunningProcess, now: Date) -> Bool {
        let name = process.name.lowercased()
        let isInterpreter = Self.isInterpreter(process)
        let words = Self.words(process)
        func runs(_ names: Set<String>) -> Bool { names.contains(name) || words.contains(where: names.contains) }

        switch self {
        case .homebrew:
            return runs(["brew", "brew.sh", "brew.rb"]) || pathComponents(process.path).contains("portable-ruby")
        case .npm:
            guard let isService = Self.launchesService(process, words: words) else { return false }
            return !isService || now.timeIntervalSince(process.startedAt) < Self.startupTime
        case .pip:
            return runs(["pip", "pip3"]) || (isInterpreter && process.arguments.contains(where: Self.mentionsPip))
        case .nodeGyp:
            return (process.arguments.first ?? "").hasPrefix("node-gyp") || runs(["node-gyp", "node-gyp.js"])
        case .playwright:
            return name.contains("playwright") || (isInterpreter && process.arguments.contains { $0.contains("playwright") })
        case .puccinialin:
            return runs(["puccinialin", "maturin", "cargo", "rustc"])
        case .gradle:
            return runs(["gradle", "gradlew"]) || (name == "java" && process.arguments.contains { $0.contains("org.gradle.") || $0.contains("gradle-") })
        }
    }

    /// `pip`、`/x/pip3.14`、`pip.__main__`、`-mpip`、`-Impip`
    private static func mentionsPip(_ argument: String) -> Bool {
        let names: Set<Substring> = ["pip", "pip3"]
        if argument.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: names.contains) { return true }
        // 合并的短选项：`m` 后面直接跟模块名
        guard argument.hasPrefix("-"), !argument.hasPrefix("--"), let option = argument.firstIndex(of: "m") else { return false }
        return names.contains(argument[argument.index(after: option)...].prefix { $0 != "." })
    }

    /// npm 启动的长期服务过了启动阶段就不再算在用，返回那个时间；其他的说不准，返回 nil
    func startupEnds(_ process: RunningProcess) -> Date? {
        guard case .npm = self, Self.launchesService(process, words: Self.words(process)) == true else { return nil }
        return process.startedAt + Self.startupTime
    }

    private static func isInterpreter(_ process: RunningProcess) -> Bool {
        let name = process.name.lowercased()
        return interpreters.contains(name) || name.hasPrefix("python") || name.hasPrefix("ruby")
    }

    /// 不限位置：解释器前面可以带任意多个选项
    private static func words(_ process: RunningProcess) -> [String] {
        isInterpreter(process) ? process.arguments.map { ($0 as NSString).lastPathComponent } : []
    }

    /// 启动的是不是长期服务；不是 npm 时返回 nil
    private static func launchesService(_ process: RunningProcess, words: [String]) -> Bool? {
        let subcommand: String?
        // npm 会把自己的进程标题改成 `npm install foo`
        let title = (process.arguments.first ?? "").split(separator: " ")
        if title.count > 1, title[0] == "npm" {
            subcommand = String(title[1])
        } else if let index = words.firstIndex(where: ["npm", "npm-cli.js", "npx", "npx-cli.js"].contains) {
            // 子命令前面有选项时分不清哪个词是子命令，按正在安装处理
            subcommand = words[index].hasPrefix("npx") ? "exec" : process.arguments.dropFirst(index + 1).first
        } else {
            return nil
        }
        return subcommand.map(npmLaunchers.contains) ?? false
    }
}
