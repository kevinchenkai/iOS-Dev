import CleanCore
import SwiftUI

/// 扫描结果。M2 只读，没有清理按钮。
struct CleanView: View {
    @Environment(ScanModel.self) private var model

    var body: some View {
        content
            .toolbar {
                if model.isScanning {
                    Button("停止", systemImage: "stop.fill") { model.cancel() }
                } else {
                    Button("扫描", systemImage: "magnifyingglass") { model.start() }
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            ContentUnavailableView {
                Label("还没有扫描", systemImage: "sparkles")
            } description: {
                Text("扫描只读取文件大小，不会修改任何内容。")
            } actions: {
                Button("开始扫描") { model.start() }
                    .buttonStyle(.borderedProminent)
            }
        case .scanning(let title):
            ProgressView(title.isEmpty ? "正在扫描…" : "正在扫描 \(title)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView("扫描失败", systemImage: "exclamationmark.triangle", description: Text(message))
        case .finished(let report):
            ReportList(report: report)
        }
    }
}

private struct ReportList: View {
    let report: ScanReport

    /// 不存在或为空的规则只在末尾汇总
    private func isEmpty(_ result: RuleResult) -> Bool {
        switch result.access {
        case .notFound: true
        case .readable: result.items.isEmpty
        case .permissionDenied, .blocked, .disabled: false
        }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("默认可清理 \((report.reclaimableBytes(in: .rebuildable) + report.reclaimableBytes(in: .leftovers)).formattedSize)")
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                    Text("另有 \(report.reclaimableBytes(in: .yourCall).formattedSize) 由你决定。数字是偏保守的估算；进废纸篓的部分，清空废纸篓后才释放。")
                        .foregroundStyle(.secondary)
                    Text("现在只能查看，清理功能在下一阶段加入。")
                        .foregroundStyle(.secondary)
                    if report.configProblem != nil {
                        Label("配置文件无效，已停用所有清理", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)
            }
            ForEach(CleanTier.allCases, id: \.self) { tier in
                let results = report.results.filter { $0.rule.tier == tier && !isEmpty($0) }
                if !results.isEmpty {
                    Section {
                        ForEach(results) { RuleRow(result: $0) }
                    } header: {
                        TierHeader(tier: tier)
                    }
                }
            }
            let empty = report.results.filter(isEmpty)
            if !empty.isEmpty {
                Section("没有内容") {
                    Text(empty.map(\.rule.title).joined(separator: "、"))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct TierHeader: View {
    let tier: CleanTier

    private var explanation: String {
        switch tier {
        case .rebuildable: "默认勾选，确认后直接删除，无法撤销"
        case .leftovers: "默认勾选，进废纸篓，可以找回"
        case .yourCall: "默认不勾选，看过影响再决定；进废纸篓，可以找回"
        case .viewOnly: "不提供清理"
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("第 \(tier.rawValue) 档　\(tier.title)")
            Text(explanation)
                .fontWeight(.regular)
                .foregroundStyle(.secondary)
        }
    }
}

private struct RuleRow: View {
    let result: RuleResult
    @State private var isExpanded: Bool

    init(result: RuleResult) {
        self.result = result
        _isExpanded = State(initialValue: result.rule.tier == .yourCall && result.items.contains { $0.state == .ready })
    }

    private var summary: String {
        let ready = result.items.filter { $0.state == .ready }
        switch result.access {
        case .permissionDenied: return "无法读取"
        case .disabled: return "已在配置里停用"
        case .notFound: return "不存在"
        case .blocked: return result.reasons.map(\.message).joined(separator: "；")
        case .readable:
            if result.rule.tier == .viewOnly {
                let isComplete = result.items.allSatisfy(\.isSizeComplete)
                if result.items.allSatisfy(\.manifests.isEmpty) { return result.items.flatMap(\.reasons).first?.message ?? "无法读取" }
                return (isComplete ? "占用 " : "至少占用 ") + result.items.reduce(0) { $0 + $1.allocatedBytes }.formattedSize
            }
            // 整条规则被拦下时直接说原因，不用展开才看得到
            if !result.reasons.isEmpty { return result.reasons.map(\.message).joined(separator: "；") }
            return ready.isEmpty ? "没有可清理的" : "预计释放 " + ready.reduce(0) { $0 + $1.reclaimableBytes }.formattedSize
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(result.items) { ItemRow(item: $0, tier: result.rule.tier) }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.rule.title)
                    Text(result.rule.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(summary)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

private struct ItemRow: View {
    let item: ScanItem
    let tier: CleanTier

    private var symbol: (name: String, color: Color, label: String) {
        switch item.state {
        case .ready where tier == .yourCall: ("questionmark.circle", .blue, "由你决定")
        case .ready: ("checkmark.circle.fill", .green, "可清理")
        case .kept: ("lock.fill", .secondary, "保留")
        case .blocked: ("minus.circle.fill", .orange, "跳过")
        case .reportOnly: ("eye", .secondary, "只显示")
        }
    }

    private var size: String {
        guard !item.manifests.isEmpty else { return "" }
        let allocated = (item.isSizeComplete ? "占用 " : "至少占用 ") + item.allocatedBytes.formattedSize
        // 两个数字口径不同，显示出来有差别时都写
        guard tier != .viewOnly, item.reclaimableBytes.formattedSize != item.allocatedBytes.formattedSize else { return allocated }
        return allocated + "，预计释放 " + item.reclaimableBytes.formattedSize
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: symbol.name)
                .foregroundStyle(symbol.color)
                .accessibilityLabel(symbol.label)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ForEach(item.paths, id: \.self) { path in
                    Text(path.displayPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path.displayPath)
                }
                // 更新包、缓存多久没动过，是决定要不要清的重要依据
                if tier == .yourCall, let date = item.latestChange {
                    Text("最近变动：\(date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !item.reasons.isEmpty {
                    Text(item.reasons.map(\.message).joined(separator: "；"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            Spacer()
            Text(size)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

extension Int64 {
    var formattedSize: String { formatted(.byteCount(style: .file)) }
}
