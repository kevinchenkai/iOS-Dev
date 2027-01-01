import Foundation

/// 一项处理的结果
public enum CleanOutcome: String, Codable, Sendable {
    /// 演练：检查全部通过，没有动手
    case wouldClean
    case trashed, deleted, restored
    /// 复核没有通过，没有动
    case skipped
    /// 动手时出错，什么都没变，或者已经恢复原状
    case failed
    /// 出错时已经处理了一部分，而且无法恢复
    case partial
    /// 取消或日志写不进去之后，没有开始
    case notStarted
}

/// 审计日志的一行。路径都以 `~/` 开头，不含用户名；不记录进程参数。
public struct AuditLine: Codable, Sendable, Equatable {
    public enum Event: String, Codable, Sendable {
        /// 整批计划，第一行
        case plan
        /// 某一项即将动手
        case start
        case result
        /// 整批结束。没有这一行说明中途退出了
        case finish
    }

    public enum Kind: String, Codable, Sendable { case clean, restore }

    public struct Item: Codable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let name: String
        public let action: CleanAction
        public let paths: [String]
        public let allocatedBytes: Int64
        public let reclaimableBytes: Int64
        public let fileCount: Int
    }

    /// 一次移动：原来在哪，在废纸篓里叫什么，以及它的身份
    public struct Move: Codable, Sendable, Equatable {
        public let path: String
        public let trashName: String
        public let device: Int32
        public let inode: UInt64
        var id: FileID { FileID(device: device, inode: inode) }
    }

    public let event: Event
    public let time: Date
    public var kind: Kind?
    public var items: [Item]?
    /// 放回原处时，是哪一批清理的
    public var source: String?
    public var item: String?
    public var moves: [Move]?
    public var outcome: CleanOutcome?
    public var message: String?
    public var removedFiles: Int?
    public var availableBytes: Int64?
    public var cancelled: Bool?

    init(_ event: Event, at time: Date) {
        self.event = event
        self.time = time
    }
}

/// 写日志的地方。测试里换成会失败的版本。
protocol AuditSink: Sendable {
    func append(_ line: AuditLine) throws
}

struct AuditLogFile: AuditSink {
    let name: String
    let file: AppendOnlyFile

    func append(_ line: AuditLine) throws {
        try file.append(Self.encoder().encode(line) + Data("\n".utf8))
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

/// 从审计日志还原出来的清理记录。只读。
public struct CleanHistory: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let batch: String
        public let item: AuditLine.Item
        /// 为 nil 表示动手之后没来得及写结果
        public internal(set) var outcome: CleanOutcome?
        public internal(set) var message: String?
        public internal(set) var moves: [AuditLine.Move] = []
        public internal(set) var removedFiles = 0
        /// 之后已经放回原处
        public internal(set) var isRestored = false

        public var id: String { batch + "/" + item.id }
        public var canRestore: Bool { !isRestored && !moves.isEmpty && (outcome == .trashed || outcome == .partial || outcome == nil) && item.action == .trash }
    }

    public struct Batch: Identifiable, Sendable {
        public let id: String
        public let startedAt: Date
        public let kind: AuditLine.Kind
        public internal(set) var entries: [Entry]
        public internal(set) var isFinished = false
        public internal(set) var wasCancelled = false
        public internal(set) var availableBefore: Int64?
        public internal(set) var availableAfter: Int64?
        var source: String?
    }

    public let batches: [Batch]
    /// 读不懂的日志文件
    public let damaged: [String]

    public static let empty = CleanHistory(batches: [], damaged: [])

    public static func load(from home: HomeDirectory) throws -> CleanHistory {
        let folder: AppFolder
        do { folder = try AppFolder(existingIn: home) } catch FileSystemError.notFound { return .empty }
        var batches: [Batch] = [], damaged: [String] = []
        for log in try folder.logs() {
            if let batch = (try? log.read()).flatMap({ batch(log.name, $0) }) { batches.append(batch) } else { damaged.append(log.name) }
        }
        let restored = Set(batches.filter { $0.kind == .restore }.flatMap { batch in
            batch.entries.filter { $0.outcome == .restored }.map { (batch.source ?? "") + "/" + $0.item.id }
        })
        for index in batches.indices where batches[index].kind == .clean {
            for entry in batches[index].entries.indices { batches[index].entries[entry].isRestored = restored.contains(batches[index].entries[entry].id) }
        }
        // 中途退出的只核对现状，不自动重做
        for index in batches.indices {
            for entry in batches[index].entries.indices where batches[index].entries[entry].outcome == nil {
                batches[index].entries[entry].message = interruption(batches[index].entries[entry].item.paths, home: home)
            }
        }
        return CleanHistory(batches: batches, damaged: damaged)
    }

    private static func interruption(_ paths: [String], home: HomeDirectory) -> String {
        let existing = paths.map { path -> Bool? in
            guard let path = try? RelativePath(Array(pathComponents(path).dropFirst())) else { return nil }
            do {
                _ = try home.handle.openDescendant(path.components.dropLast()).metadata(path.components.last!)
                return true
            } catch FileSystemError.notFound {
                return false
            } catch {
                return nil
            }
        }
        let state = if existing.contains(nil) { "原位置现在无法确认" }
            else if existing.allSatisfy({ $0 == true }) { "原位置还在，里面的内容可能已经少了一部分" }
            else if existing.allSatisfy({ $0 == false }) { "原位置已经没有了" }
            else { "原位置只剩一部分" }
        return "处理到这里时中途退出了。" + state
    }

    private static func batch(_ name: String, _ data: Data) -> Batch? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // 写到一半断电时，最后一行可能不完整，前面的仍然有效
        let lines = data.split(separator: UInt8(ascii: "\n"))
        let complete = data.last == UInt8(ascii: "\n") ? lines[...] : lines.dropLast()
        let parsed = complete.compactMap { try? decoder.decode(AuditLine.self, from: $0) }
        guard parsed.count == complete.count, let plan = parsed.first, plan.event == .plan, let items = plan.items, let kind = plan.kind else { return nil }

        var batch = Batch(
            id: name, startedAt: plan.time, kind: kind,
            entries: items.map { Entry(batch: name, item: $0, outcome: .notStarted) }, availableBefore: plan.availableBytes, source: plan.source
        )
        for line in parsed.dropFirst() {
            if line.event == .finish {
                batch.isFinished = true
                batch.wasCancelled = line.cancelled ?? false
                batch.availableAfter = line.availableBytes
                continue
            }
            guard let index = batch.entries.firstIndex(where: { $0.item.id == line.item }) else { return nil }
            batch.entries[index].outcome = line.event == .start ? nil : line.outcome
            batch.entries[index].message = line.message
            batch.entries[index].moves = line.moves ?? []
            batch.entries[index].removedFiles = line.removedFiles ?? 0
        }
        return batch
    }
}
