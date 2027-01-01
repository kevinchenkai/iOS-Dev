import Darwin
import Foundation

public struct RunningProcess: Sendable {
    public let id: Int32
    /// 可执行文件的真实路径
    public let path: String
    /// 前几个启动参数。可能含密钥：只用于匹配，不显示、不记录。
    let arguments: [String]
    public let startedAt: Date

    public init(id: Int32, path: String, arguments: [String] = [], startedAt: Date = .distantPast) {
        self.id = id
        self.path = path
        self.arguments = arguments
        self.startedAt = startedAt
    }

    public var name: String { (path as NSString).lastPathComponent }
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
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return ProcessSnapshot(processes: [], isComplete: false) }
        var pids = [Int32](repeating: 0, count: capacity + 256)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        guard count > 0, count < pids.count else { return ProcessSnapshot(processes: [], isComplete: false) }

        let user = getuid()
        var argumentReader = ArgumentReader()
        var isComplete = true
        var processes: [RunningProcess] = []
        for pid in pids.prefix(count) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            let isOwn = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_uid == user

            var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
            guard length > 0 else {
                // 自己的进程读不到路径，又不是因为刚退出，说明信息不完整
                if isOwn, errno != ESRCH { isComplete = false }
                continue
            }
            processes.append(RunningProcess(
                id: pid,
                path: String(decoding: buffer.prefix(length), as: UTF8.self),
                arguments: isOwn ? argumentReader.read(pid) : [],
                startedAt: isOwn ? Date(timeIntervalSince1970: Double(info.pbi_start_tvsec)) : .distantPast
            ))
        }
        return ProcessSnapshot(processes: processes, isComplete: isComplete)
    }

    private struct ArgumentReader {
        private var buffer: [UInt8]

        init() {
            var size: Int32 = 0
            var length = MemoryLayout<Int32>.size
            var mib = [CTL_KERN, KERN_ARGMAX]
            sysctl(&mib, 2, &size, &length, nil, 0)
            buffer = [UInt8](repeating: 0, count: max(Int(size), 1 << 20))
        }

        /// 布局：参数个数、可执行文件路径、补零、各参数（后面是环境变量，不读）
        mutating func read(_ pid: Int32, limit: Int = 4) -> [String] {
            var mib = [CTL_KERN, KERN_PROCARGS2, pid]
            var length = buffer.count
            guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0, length > 4 else { return [] }
            let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
            let bytes = buffer[4..<length]
            guard var index = bytes.firstIndex(of: 0) else { return [] }
            while index < bytes.endIndex, bytes[index] == 0 { index += 1 }

            var arguments: [String] = []
            while arguments.count < min(Int(count), limit), index < bytes.endIndex {
                let end = bytes[index...].firstIndex(of: 0) ?? bytes.endIndex
                arguments.append(String(decoding: bytes[index..<end], as: UTF8.self))
                index = end + 1
            }
            return arguments
        }
    }
}

/// 识别某个工具是否在运行
public enum ToolSignature: Sendable {
    case homebrew, npm, pip, nodeGyp, playwright, puccinialin

    func matches(_ process: RunningProcess, now: Date) -> Bool {
        let words = process.arguments.prefix(3).map { ($0 as NSString).lastPathComponent }
        let title = process.arguments.first ?? ""
        func runs(_ names: Set<String>) -> Bool { names.contains(process.name) || words.contains(where: names.contains) }

        switch self {
        case .homebrew:
            return runs(["brew", "brew.sh", "brew.rb"]) || process.path.contains("/Homebrew/vendor/portable-ruby/")
        case .npm:
            // `npm exec`、`npm run` 启动的服务会一直挂着，用到缓存只在刚启动时；
            // 它们再去装包时，会有单独的 npm 进程
            let isLauncher = ["npm exec", "npm run", "npm start"].contains(where: title.hasPrefix)
                || runs(["npx", "npx-cli.js"])
                || (runs(["npm", "npm-cli.js"]) && !Set(["exec", "run", "start"]).isDisjoint(with: process.arguments))
            if isLauncher { return now.timeIntervalSince(process.startedAt) < 10 * 60 }
            return title.hasPrefix("npm ") || runs(["npm", "npm-cli.js"])
        case .pip:
            return runs(["pip", "pip3"]) || words.contains { $0.hasPrefix("pip3.") }
        case .nodeGyp:
            return title.hasPrefix("node-gyp") || runs(["node-gyp", "node-gyp.js"])
        case .playwright:
            return runs(["playwright", "playwright-core", "playwright-mcp"])
        case .puccinialin:
            return runs(["puccinialin", "maturin"])
        }
    }
}
