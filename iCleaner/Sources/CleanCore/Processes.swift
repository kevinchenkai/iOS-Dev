import Darwin
import Foundation

public struct RunningProcess: Sendable {
    public let id: Int32
    /// 可执行文件的真实路径
    public let path: String
    /// 启动参数。可能含密钥：只用于匹配，不显示、不记录。
    let arguments: [String]
    public let startedAt: Date

    public init(id: Int32, path: String, arguments: [String] = [], startedAt: Date = .distantPast) {
        self.id = id
        self.path = path
        self.arguments = arguments
        self.startedAt = startedAt
    }

    public var name: String { (path as NSString).lastPathComponent }

    /// 是不是某个 App 的主程序或辅助进程，例如 `Claude.app`；也可以直接写进程名
    func belongs(toApp app: String) -> Bool {
        let app = normalizedName(app)
        return normalizedName(path).contains("/" + app + "/") || normalizedName(name) == app
    }
}

public struct ProcessSnapshot: Sendable {
    public let processes: [RunningProcess]
    /// 为 false 时有进程读不出来，只能按“占用未知”处理
    public let isComplete: Bool

    public init(processes: [RunningProcess], isComplete: Bool) {
        self.processes = processes
        self.isComplete = isComplete
    }
}

public protocol ProcessProvider: Sendable {
    func snapshot() -> ProcessSnapshot
}

/// 用系统接口读取进程列表，不启动外部命令
public struct SystemProcessProvider: ProcessProvider {
    public init() {}

    public func snapshot() -> ProcessSnapshot {
        Self.snapshot(of: Self.processIDs(), calls: .live())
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
        var isComplete = true
        var processes: [RunningProcess] = []
        for pid in pids ?? [] {
            switch read(pid, calls) {
            case .process(let process): processes.append(process)
            case .exited: continue
            case .unreadable: isComplete = false
            }
        }
        // 连自己都读不全，说明结果不可信
        guard processes.contains(where: { $0.id == getpid() && !$0.arguments.isEmpty }) else {
            return ProcessSnapshot(processes: processes, isComplete: false)
        }
        return ProcessSnapshot(processes: processes, isComplete: isComplete)
    }

    private enum Outcome {
        case process(RunningProcess)
        case exited
        case unreadable
    }

    private static func read(_ pid: Int32, _ calls: ProcessCalls) -> Outcome {
        let owner: ProcessCalls.Owner?
        switch calls.owner(pid) {
        case .success(let value): owner = value
        case .failure(let error) where error.code == .ESRCH: return .exited
        case .failure(let error) where error.code == .EPERM: owner = nil // 系统只对其他用户的进程返回无权限
        case .failure: return .unreadable
        }

        let path: String
        switch calls.path(pid) {
        case .success(let value): path = value
        case .failure(let error) where error.code == .ESRCH: return .exited
        case .failure: return owner?.userID == getuid() ? .unreadable : .exited
        }
        // 其他用户的进程读不到参数，但它们也不会使用当前用户的缓存
        guard let owner, owner.userID == getuid() else { return .process(RunningProcess(id: pid, path: path)) }

        guard let arguments = calls.arguments(pid) else {
            // 读参数时进程可能刚好退出，再确认一次
            if case .failure(let error) = calls.owner(pid), error.code == .ESRCH { return .exited }
            return .unreadable
        }
        return .process(RunningProcess(id: pid, path: path, arguments: arguments, startedAt: owner.startedAt))
    }
}

/// 读取单个进程的系统调用。测试里换成假的，用来模拟读取失败。
struct ProcessCalls {
    struct Owner {
        let userID: UInt32
        let startedAt: Date
    }

    var owner: (Int32) -> Result<Owner, POSIXError>
    var path: (Int32) -> Result<String, POSIXError>
    var arguments: (Int32) -> [String]?

    static func live() -> ProcessCalls {
        let reader = ArgumentReader()
        return ProcessCalls(owner: systemOwner, path: systemPath, arguments: reader.read)
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private static func systemOwner(_ pid: Int32) -> Result<Owner, POSIXError> {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return .failure(lastError()) }
        return .success(Owner(userID: info.pbi_uid, startedAt: Date(timeIntervalSince1970: Double(info.pbi_start_tvsec))))
    }

    private static func systemPath(_ pid: Int32) -> Result<String, POSIXError> {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        errno = 0
        let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
        guard length > 0 else { return .failure(lastError()) }
        return .success(String(decoding: buffer.prefix(length), as: UTF8.self))
    }

    /// 复用一块大缓冲区
    private final class ArgumentReader {
        private static let maximumCount = 256
        private static let maximumLength = 4096
        private var buffer: [UInt8]

        init() {
            var size: Int32 = 0
            var length = MemoryLayout<Int32>.size
            var mib = [CTL_KERN, KERN_ARGMAX]
            sysctl(&mib, 2, &size, &length, nil, 0)
            buffer = [UInt8](repeating: 0, count: max(Int(size), 1 << 20))
        }

        /// 布局：参数个数、可执行文件路径、补零、各参数（后面是环境变量，不读）。读取失败返回 nil。
        func read(_ pid: Int32) -> [String]? {
            var mib = [CTL_KERN, KERN_PROCARGS2, pid]
            var length = buffer.count
            guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0, length > 4 else { return nil }
            let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
            let bytes = buffer[4..<length]
            guard var index = bytes.firstIndex(of: 0) else { return nil }
            while index < bytes.endIndex, bytes[index] == 0 { index += 1 }

            var arguments: [String] = []
            while arguments.count < min(Int(count), Self.maximumCount), index < bytes.endIndex {
                let end = bytes[index...].firstIndex(of: 0) ?? bytes.endIndex
                arguments.append(String(decoding: bytes[index..<end].prefix(Self.maximumLength), as: UTF8.self))
                index = end + 1
            }
            return arguments
        }
    }
}

/// 识别某个工具是否在运行。拿不准时偏向“在运行”。
public enum ToolSignature: Sendable {
    case homebrew, npm, pip, nodeGyp, playwright, puccinialin, gradle

    private static let interpreters: Set<String> = ["node", "bun", "deno", "ruby", "bash", "sh", "zsh", "dash", "env", "java"]
    /// 这些子命令启动的服务会一直挂着，用到缓存只在刚启动时；它们再去装包时会有单独的 npm 进程
    private static let npmLaunchers: Set<String> = ["exec", "x", "run", "run-script", "start"]

    func matches(_ process: RunningProcess, now: Date) -> Bool {
        let name = process.name.lowercased()
        let isInterpreter = Self.interpreters.contains(name) || name.hasPrefix("python") || name.hasPrefix("ruby")
        // 不限位置：解释器前面可以带任意多个选项
        let words = isInterpreter ? process.arguments.map { ($0 as NSString).lastPathComponent } : []
        func runs(_ names: Set<String>) -> Bool { names.contains(name) || words.contains(where: names.contains) }

        switch self {
        case .homebrew:
            return runs(["brew", "brew.sh", "brew.rb"]) || process.path.contains("/Homebrew/vendor/portable-ruby/")
        case .npm:
            return isNpmBusy(process, words: words, now: now)
        case .pip:
            return runs(["pip", "pip3", "-mpip"]) || words.contains { $0.hasPrefix("pip3.") }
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

    private func isNpmBusy(_ process: RunningProcess, words: [String], now: Date) -> Bool {
        let subcommand: String?
        // npm 会把自己的进程标题改成 `npm install foo`
        let title = (process.arguments.first ?? "").split(separator: " ")
        if title.count > 1, title[0] == "npm" {
            subcommand = String(title[1])
        } else if let index = words.firstIndex(where: ["npm", "npm-cli.js", "npx", "npx-cli.js"].contains) {
            subcommand = words[index].hasPrefix("npx") ? "exec" : process.arguments.dropFirst(index + 1).first { !$0.hasPrefix("-") }
        } else {
            return false
        }
        guard let subcommand, Self.npmLaunchers.contains(subcommand) else { return true }
        return now.timeIntervalSince(process.startedAt) < 10 * 60
    }
}
