import Foundation

public enum ItemState: String, Sendable {
    /// 可以处理，等待确认
    case ready
    /// 有问题，不能处理
    case blocked
    /// 按规则保留
    case kept
    /// 只显示大小
    case reportOnly
}

/// 一个候选项。可能含多个处理对象（例如版本链接和它的实体），要么全部处理，要么都不处理。
public struct ScanItem: Identifiable, Sendable {
    public let ruleID: String
    public let name: String
    public let paths: [RelativePath]
    public let state: ItemState
    public let reasons: [BlockReason]
    /// 每个处理对象的完整清单。保留的项不遍历，为空。
    public let manifests: [TreeManifest]

    public var id: String { Self.id(rule: ruleID, name: name) }
    static func id(rule: String, name: String) -> String { rule + "/" + name }
    public var allocatedBytes: Int64 { manifests.reduce(0) { $0 + $1.allocatedBytes } }
    public var reclaimableBytes: Int64 { manifests.reduce(0) { $0 + $1.reclaimableBytes } }
    public var fileCount: Int { manifests.reduce(0) { $0 + $1.fileCount } }
    /// 为 false 时大小只是已读到的部分，或者根本没有统计
    public var isSizeComplete: Bool { !manifests.isEmpty && manifests.allSatisfy(\.isComplete) }
    public var latestChange: Date? { manifests.map(\.latestChange).max()?.date }

    /// 跳过的项要怎样才能清理：先退出相关程序，或者等到某个时间，或者两样都要
    public struct Remedy: Equatable, Sendable {
        public let needsQuit: Bool
        public let after: Date?
    }

    /// 有一个原因不是等一等或退出程序就能解决的，就是 nil
    public var remedy: Remedy? {
        guard state == .blocked, !reasons.isEmpty else { return nil }
        let lasting = reasons.filter { $0.clearsAt == nil }
        guard lasting.allSatisfy({ [.appRunning, .inUse].contains($0.code) }) else { return nil }
        return Remedy(needsQuit: !lasting.isEmpty, after: reasons.compactMap(\.clearsAt).max())
    }
}

public struct RuleResult: Identifiable, Sendable {
    public enum Access: String, Sendable {
        case readable, notFound, permissionDenied, blocked, disabled
    }

    public let rule: CleanRule
    public let access: Access
    /// 整条规则不能执行的原因
    public let reasons: [BlockReason]
    public let items: [ScanItem]

    public var id: String { rule.id }

    /// 只因为相关程序正在运行才没列入的项，退出之后大约能释放多少
    public var waitingBytes: Int64 {
        guard !reasons.isEmpty, reasons.allSatisfy({ [.appRunning, .inUse].contains($0.code) }) else { return 0 }
        return items.filter { $0.state == .blocked && $0.reasons == reasons }.reduce(0) { $0 + $1.reclaimableBytes }
    }
}

extension RuleResult {
    /// 跳过的项里，什么都不用做、等一等就能清理的，最早是什么时候
    public var readyAfter: Date? { items.compactMap { $0.remedy.flatMap { $0.needsQuit ? nil : $0.after } }.min() }
}

public struct ScanReport: Sendable {
    public let startedAt: Date
    public let duration: Duration
    public let configProblem: RuleConfig.Invalid?
    /// 不为 nil 时查不全谁在用，全部跳过；里面是读不出来的进程，可能为空
    let unreadableProcesses: [String]?
    /// 这次扫描用的配置
    let config: RuleConfig
    public let results: [RuleResult]

    /// 用户设置的“始终保留”
    public var keepPaths: [RelativePath] { config.keepPaths }

    public var readyItems: [ScanItem] { results.flatMap(\.items).filter { $0.state == .ready } }

    /// 查不全谁在用时，说明是哪个进程、怎么处理
    public var usageProblem: String? {
        unreadableProcesses.map { names in
            names.isEmpty
                ? "读不全正在运行的程序，为了安全全部跳过。请稍后重新扫描，还不行就重启电脑。"
                : "读不出这些程序在用什么，为了安全全部跳过：\(names.joined(separator: "、"))。多半是应用更新后留下的旧进程：退出这个应用，或在“活动监视器”里退出这个进程，再重新扫描。"
        }
    }

    /// 某一档里可处理项的预计释放量。各档分开算：进废纸篓的要清空后才释放，第 3 档要用户勾选才算数。
    public func reclaimableBytes(in tier: CleanTier) -> Int64 {
        results.filter { $0.rule.tier == tier }.flatMap(\.items).filter { $0.state == .ready }.reduce(0) { $0 + $1.reclaimableBytes }
    }
}

// MARK: - JSON

extension ScanReport {
    /// 供命令行和评审核对。路径以 `~/` 开头，不含用户名；不含文件清单。
    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Output(self))
    }

    private struct Output: Encodable {
        struct Reason: Encodable {
            let code: String
            let message: String
            init(_ reason: BlockReason) { code = reason.code.rawValue; message = reason.message }
        }

        struct Item: Encodable {
            let name: String
            let paths: [String]
            let state: String
            let reasons: [Reason]
            let allocatedBytes: Int64?
            let reclaimableBytes: Int64?
            let sizeIsComplete: Bool?
            let fileCount: Int?
            let latestChange: Date?

            init(_ item: ScanItem) {
                name = item.name
                paths = item.paths.map(\.displayPath)
                state = item.state.rawValue
                reasons = item.reasons.map(Reason.init)
                // 没有遍历过的项不写大小，避免看成 0
                let measured = !item.manifests.isEmpty
                allocatedBytes = measured ? item.allocatedBytes : nil
                reclaimableBytes = measured ? item.reclaimableBytes : nil
                sizeIsComplete = measured ? item.isSizeComplete : nil
                fileCount = measured ? item.fileCount : nil
                latestChange = item.latestChange
            }
        }

        struct Rule: Encodable {
            let id: String
            let title: String
            let tier: Int
            let root: String
            let action: String
            let selectedByDefault: Bool
            let accessStatus: String
            let reasons: [Reason]
            let items: [Item]

            init(_ result: RuleResult) {
                id = result.rule.id
                title = result.rule.title
                tier = result.rule.tier.rawValue
                root = result.rule.root.displayPath
                action = result.rule.action.rawValue
                selectedByDefault = result.rule.tier.selectedByDefault
                accessStatus = result.access.rawValue
                reasons = result.reasons.map(Reason.init)
                items = result.items.map(Item.init)
            }
        }

        let schemaVersion = 2
        let startedAt: Date
        let seconds: Double
        let configProblem: String?
        /// 键是分档编号
        let reclaimableBytesByTier: [String: Int64]
        let rules: [Rule]

        init(_ report: ScanReport) {
            startedAt = report.startedAt
            seconds = Double(report.duration.components.seconds) + Double(report.duration.components.attoseconds) / 1e18
            configProblem = report.configProblem.map { "\($0)" }
            reclaimableBytesByTier = Dictionary(uniqueKeysWithValues: CleanTier.allCases.filter { $0 != .viewOnly }.map { ("\($0.rawValue)", report.reclaimableBytes(in: $0)) })
            rules = report.results.map(Rule.init)
        }
    }
}
