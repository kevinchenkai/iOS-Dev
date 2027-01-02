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

        var rule: CleanRule? { RuleCatalog.all.first { ScanItem.id(rule: $0.id, name: name) == id && $0.action == action } }

        /// 处理对象的位置。日志只是数据：路径不属于这条规则、写法对不上或者在禁区里时为 nil，这时不能据此访问磁盘
        var targets: [RelativePath]? {
            guard let rule, rule.action != .reportOnly else { return nil }
            let root = rule.root.components
            let targets = paths.compactMap(RelativePath.init(displayPath:))
            guard targets.count == paths.count, targets.allSatisfy({ path in
                path.components.count > root.count && path.components.starts(with: root) && PathPolicy().denial(for: path) == nil
            }), rule.couldList(name, targets: targets.map { Array($0.components.dropFirst(root.count)) }) else { return nil }
            return targets
        }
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
    /// 第几批。时钟可能往回跳，批次的先后只看它
    public var sequence: Int?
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

/// 移走的那个对象现在在哪。按身份确认，不看名称
enum Whereabouts {
    case original, trash
    /// 两边都没有，或者名称下已经是别的东西
    case gone
    /// 有一边读不出来
    case unknown
}

extension AuditLine.Move {
    /// 调用前路径必须已经核对过（见 `AuditLine.Item.targets`）
    func whereabouts(in home: HomeDirectory) -> Whereabouts {
        func isHere(_ node: () throws -> FileNode) -> Bool? {
            do { return try node().id == id } catch FileSystemError.notFound { return false } catch { return nil }
        }
        guard let path = RelativePath(displayPath: path) else { return .unknown }
        let isInPlace = isHere { try home.handle.openDescendant(path.components.dropLast()).metadata(path.components.last!) }
        if isInPlace == true { return .original }
        let isInTrash = isHere { try EntryPlace.trash(of: home, trashName).metadata() }
        if isInTrash == true { return .trash }
        return isInPlace == nil || isInTrash == nil ? .unknown : .gone
    }
}

/// 从审计日志还原出来的清理记录。只读。
public struct CleanHistory: Sendable {
    /// 能不能放回原处。看的是东西现在在哪，不只看日志怎么写
    public enum Recovery: Sendable {
        /// 没有移走过东西
        case nothing
        /// 都找得到，至少有一部分还在废纸篓里
        case possible
        /// 已经全部回到原处
        case done
        /// 有一部分已经不在了。同一组的东西缺一不可，所以不放回
        case lost
        /// 同一个东西后来又被清理过，由后来那条记录负责放回
        case superseded
        case unknown
    }

    public struct Entry: Identifiable, Sendable {
        public let batch: String
        public let item: AuditLine.Item
        /// 为 nil 表示动手之后没来得及写结果
        public internal(set) var outcome: CleanOutcome?
        public internal(set) var message: String?
        /// 动手时整组的身份。只完成了一部分时也是整组，不是只有移走的那些
        public internal(set) var moves: [AuditLine.Move] = []
        public internal(set) var removedFiles = 0
        public internal(set) var recovery = Recovery.nothing
        /// 读取记录时还在废纸篓里的那些
        public internal(set) var waiting: [AuditLine.Move] = []
        /// 曾经放回成功过。只是历史，现在在哪看 `recovery`
        public internal(set) var wasRestored = false
        /// 废纸篓里还有它移过去的东西，或者看不清有没有
        var hasLeftovers = false

        public var id: String { Self.id(batch: batch, item: item.id) }
        static func id(batch: String, item: String) -> String { batch + "/" + item }
        public var canRestore: Bool { recovery == .possible }
        public var isRestored: Bool { recovery == .done }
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
        let sequence: Int
    }

    public let batches: [Batch]
    /// 读不懂，或者前后矛盾的日志文件。里面写的位置一概不去看
    public let damaged: [String]

    /// 下一批的批次号。有日志读不出来时，不知道已经用到几号，为 nil，这时不能开始新的一批
    let nextSequence: Int?

    public static let empty = CleanHistory(batches: [], damaged: [], nextSequence: 1)
    private static let sequences = 1..<1_000_000_000

    /// 过期后可以清掉的日志。废纸篓里还有它移过去的东西时不能清，没有它就找不到原来的位置；
    /// 对应的放回记录也一起留着。损坏的不在这里面，留给用户看
    var expendable: Set<String> {
        let needed = Set(batches.filter { $0.entries.contains(where: \.hasLeftovers) }.map(\.id))
        return Set(batches.filter { !needed.contains($0.id) && !needed.contains($0.source ?? "") }.map(\.id))
    }

    func entry(_ id: String) -> Entry? { batches.lazy.flatMap(\.entries).first { $0.id == id } }

    public static func load(from home: HomeDirectory) throws -> CleanHistory {
        let folder: AppFolder
        do { folder = try AppFolder(existingIn: home) } catch FileSystemError.notFound { return .empty }
        var batches: [Batch] = [], damaged: [String] = [], used: [Int?] = []
        for log in try folder.logs() {
            let data = try? log.read()
            used.append(data.flatMap(usedSequence))
            if let batch = data.flatMap({ batch(log.name, $0) }) { batches.append(batch) } else { damaged.append(log.name) }
        }
        // 有一份说不清用了几号，就不知道下一个是几号
        let next = used.contains(nil) ? nil : (used.compactMap(\.self).max() ?? 0) + 1

        // 批次号重复就说不清先后，都不认
        let repeated = Dictionary(grouping: batches, by: \.sequence).filter { $0.value.count > 1 }
        batches.removeAll { batch in
            guard repeated[batch.sequence] != nil else { return false }
            damaged.append(batch.id)
            return true
        }

        // 放回的记录要和它说的那次清理逐项对得上，否则不认。那次清理的日志已经过期时，只当作历史
        let cleaned = Dictionary(uniqueKeysWithValues: batches.map { ($0.id, $0) })
        batches.removeAll { batch in
            guard batch.kind == .restore, let source = batch.source, let original = cleaned[source] else { return false }
            let entry = batch.entries[0]
            let isConsistent = original.kind == .clean && original.sequence < batch.sequence && original.entries.contains { $0.item == entry.item && entry.moves.allSatisfy($0.moves.contains) }
            if !isConsistent { damaged.append(batch.id) }
            return !isConsistent
        }

        // 只有清理记录能放回；放回的记录用来判断那次清理后来怎么样了
        var restored: Set<String> = [], attempted: Set<String> = []
        // 同一个东西可能被清理过几次，最后那次负责。那时它一定在原处，否则不会再被清理。
        // 在废纸篓里叫不同名称的各算各的：同一个文件可以有几个名称（硬链接）
        var owners: [FileID: [String: Entry.ID]] = [:]
        for batch in batches.sorted(by: { $0.sequence < $1.sequence }) where batch.kind == .clean {
            for entry in batch.entries { for move in entry.moves { owners[move.id, default: [:]][move.trashName] = entry.id } }
        }
        for batch in batches where batch.kind == .restore {
            for entry in batch.entries {
                let source = Entry.id(batch: batch.source ?? "", item: entry.item.id)
                if entry.outcome == .restored { restored.insert(source) }
                if [nil, .partial, .restored].contains(entry.outcome) { attempted.insert(source) }
            }
        }
        for batch in batches.indices {
            for index in batches[batch].entries.indices {
                var entry = batches[batch].entries[index]
                let places = entry.moves.map { $0.whereabouts(in: home) }
                if batches[batch].kind == .clean, !places.isEmpty {
                    let found = zip(entry.moves, places)
                    entry.waiting = found.filter { $0.1 == .trash }.map(\.0)
                    entry.hasLeftovers = places.contains { $0 == .trash || $0 == .unknown }
                    entry.wasRestored = restored.contains(entry.id)
                    // 当时放回过不代表现在还在原处，所以只看现状
                    entry.recovery = if found.contains(where: { $0.1 != .original && owners[$0.0.id]?[$0.0.trashName] != entry.id }) { .superseded }
                        else if places.contains(.unknown) { .unknown }
                        else if places.contains(.gone) { .lost }
                        else if places.contains(.trash) { .possible }
                        else if entry.outcome == nil, !attempted.contains(entry.id) { .nothing }
                        else { .done }
                }
                // 中途退出的只核对现状，不自动重做
                if entry.outcome == nil {
                    entry.message = "处理到这里时中途退出了。" + (places.isEmpty ? remains(of: entry.item, in: home) : summary(places))
                }
                batches[batch].entries[index] = entry
            }
        }
        return CleanHistory(batches: batches, damaged: damaged, nextSequence: next.flatMap { sequences.contains($0) ? $0 : nil })
    }

    private static func summary(_ places: [Whereabouts]) -> String {
        if places.contains(.unknown) { "东西在哪现在无法确认" }
            else if places.contains(.gone) { "有内容既不在原处，也不在废纸篓里" }
            else if !places.contains(.trash) { "东西都在原处" }
            else if !places.contains(.original) { "东西都在废纸篓里" }
            else { "一部分在原处，一部分在废纸篓里" }
    }

    /// 直接删除到一半退出的，看看还剩什么
    private static func remains(of item: AuditLine.Item, in home: HomeDirectory) -> String {
        let existing = (item.targets ?? []).map { path -> Bool? in
            do {
                _ = try home.handle.openDescendant(path.components.dropLast()).metadata(path.components.last!)
                return true
            } catch FileSystemError.notFound {
                return false
            } catch {
                return nil
            }
        }
        return if existing.isEmpty || existing.contains(nil) { "原位置现在无法确认" }
            else if existing.allSatisfy({ $0 == true }) { "原位置还在，里面的内容可能已经少了一部分" }
            else if existing.allSatisfy({ $0 == false }) { "原位置已经没有了" }
            else { "原位置只剩一部分" }
    }

    // MARK: 读日志

    static func isLog(_ name: String, _ data: Data) -> Bool { batch(name, data) != nil }

    /// 写完整的各行，读不懂的为 nil。写到一半断电时，最后一行可能不完整，前面的仍然有效
    private static func lines(_ data: Data) -> [AuditLine?] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = data.split(separator: UInt8(ascii: "\n"))
        return (data.last == UInt8(ascii: "\n") ? lines[...] : lines.dropLast()).map { try? decoder.decode(AuditLine.self, from: $0) }
    }

    /// 这份日志用掉的批次号，只看计划那一行：后面坏了也算用过，否则修好之后会撞号。
    /// 一行都没写完整的还没开始动手，没用过号，为 0；计划读不懂、号不合法时说不清，为 nil
    private static func usedSequence(_ data: Data) -> Int? {
        guard let plan = lines(data).first else { return 0 }
        guard plan?.event == .plan, let sequence = plan?.sequence, sequences.contains(sequence) else { return nil }
        return sequence
    }

    /// 还原一批。前后必须完全对得上，有一处矛盾就整份不认：之后会按里面的位置去看磁盘、放回东西
    private static func batch(_ name: String, _ data: Data) -> Batch? {
        let complete = lines(data), parsed = complete.compactMap(\.self)
        guard parsed.count == complete.count, let plan = parsed.first, plan.event == .plan, let items = plan.items, let kind = plan.kind,
              let sequence = plan.sequence, sequences.contains(sequence),
              let named = AppFolder.date(ofLog: name), abs(plan.time.timeIntervalSince(named)) <= 1,
              Set(items.map(\.id)).count == items.count, items.allSatisfy({ $0.rule != nil }),
              kind == .clean || items.count == 1 && plan.source != nil else { return nil }

        var batch = Batch(
            id: name, startedAt: plan.time, kind: kind,
            entries: items.map { Entry(batch: name, item: $0, outcome: .notStarted) }, availableBefore: plan.availableBytes,
            source: plan.source, sequence: sequence
        )
        // 每一项最多一次开始、一次结果，做完一项才轮到下一项
        var started: Int?, closed: Set<Int> = []
        for line in parsed.dropFirst() {
            guard !batch.isFinished else { return nil }
            if line.event == .finish {
                guard started == nil else { return nil }
                batch.isFinished = true
                batch.wasCancelled = line.cancelled ?? false
                batch.availableAfter = line.availableBytes
                continue
            }
            guard let index = items.firstIndex(where: { $0.id == line.item }), !closed.contains(index) else { return nil }
            let moves = line.moves ?? []
            switch line.event {
            case .start:
                guard started == nil, canStart(items[index], moves, kind) else { return nil }
                started = index
                batch.entries[index].outcome = nil
            case .result:
                guard started == nil || started == index, let outcome = line.outcome,
                      isPossible(outcome, of: items[index], kind, started: started == index ? batch.entries[index].moves : nil, moves) else { return nil }
                started = nil
                closed.insert(index)
                batch.entries[index].outcome = outcome
                batch.entries[index].message = line.message
                batch.entries[index].removedFiles = line.removedFiles ?? 0
                // 结果行可能只写了没退回的那几个，整组的身份以开始时为准
                if [.failed, .skipped].contains(outcome) { batch.entries[index].moves = [] }
                continue
            case .plan, .finish: return nil
            }
            batch.entries[index].moves = moves
        }
        return batch
    }

    /// 清理时要移的正好是计划里的那些；放回时可以只是其中一部分，其余的本来就在原处
    private static func canStart(_ item: AuditLine.Item, _ moves: [AuditLine.Move], _ kind: AuditLine.Kind) -> Bool {
        guard item.targets != nil else { return false }
        guard item.action == .trash else { return kind == .clean && moves.isEmpty }
        let paths = moves.map(\.path)
        return Set(paths).count == paths.count && Set(moves.map(\.trashName)).count == moves.count
            && moves.allSatisfy { RelativePath.isValid($0.trashName) && !PathPolicy.isForbiddenName($0.trashName) }
            && (kind == .clean ? paths == item.paths : !paths.isEmpty && Set(paths).isSubset(of: item.paths))
    }

    /// 结果要和开始时写的对得上。`started` 为 nil 表示没有动过手
    private static func isPossible(
        _ outcome: CleanOutcome, of item: AuditLine.Item, _ kind: AuditLine.Kind, started: [AuditLine.Move]?, _ moves: [AuditLine.Move]
    ) -> Bool {
        switch outcome {
        case .trashed: kind == .clean && item.action == .trash && started == moves
        case .restored: kind == .restore && started == moves
        case .deleted: item.action == .delete && started != nil && moves.isEmpty
        case .partial: started.map { all in moves.allSatisfy(all.contains) } ?? false
        case .failed: started != nil && moves.isEmpty
        case .skipped: moves.isEmpty
        case .wouldClean, .notStarted: false
        }
    }
}
