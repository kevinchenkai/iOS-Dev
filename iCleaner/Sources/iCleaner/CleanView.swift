import CleanCore
import SwiftUI

/// 扫描结果和勾选。这里不动文件，点“清理…”先演练，再到确认面板。
struct CleanView: View {
    @Environment(ScanModel.self) private var model
    @Environment(CleanModel.self) private var clean

    var body: some View {
        content
            .sheet(isPresented: Binding(get: { clean.isPresented }, set: { _ in })) { ConfirmSheet() }
            .alert("没有保存", isPresented: Binding(get: { model.keepProblem != nil }, set: { if !$0 { model.dismissKeepProblem() } })) {
                Button("好") { model.dismissKeepProblem() }
            } message: {
                Text(model.keepProblem ?? "")
            }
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
                .safeAreaInset(edge: .bottom, spacing: 0) { SelectionBar(report: report) }
        }
    }
}

/// 已勾选的合计。直接删除和进废纸篓分开写
private struct SelectionBar: View {
    let report: ScanReport
    @Environment(CleanModel.self) private var clean

    var body: some View {
        let items = clean.selection(in: report)
        let actions = Dictionary(uniqueKeysWithValues: report.results.map { ($0.rule.id, $0.rule.action) })
        HStack(spacing: 16) {
            ForEach([CleanAction.delete, .trash], id: \.self) { action in
                let chosen = items.filter { actions[$0.ruleID] == action }
                Text("\(action == .delete ? "直接删除" : "移入废纸篓") \(chosen.count) 项，\(chosen.reduce(0) { $0 + $1.reclaimableBytes }.formattedSize)")
                    .monospacedDigit()
                    .foregroundStyle(chosen.isEmpty ? .secondary : .primary)
            }
            Spacer()
            Button("全不选") { clean.deselect(items) }
                .disabled(items.isEmpty)
            Button("清理…") { clean.rehearse(items) }
                .buttonStyle(.borderedProminent)
                .disabled(items.isEmpty)
                .help("先演练一遍并列出明细，确认后才会动手")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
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
                VStack(alignment: .leading, spacing: 6) {
                    // 能不能撤销、什么时候释放都不同，不能加成一个数
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                        ForEach(CleanTier.allCases.filter { $0 != .viewOnly }, id: \.self) { tier in
                            GridRow {
                                Label(tier.outcome, systemImage: tier.symbol.name)
                                    .foregroundStyle(tier.symbol.color)
                                Text(report.reclaimableBytes(in: tier).formattedSize)
                                    .monospacedDigit()
                                    .gridColumnAlignment(.trailing)
                            }
                        }
                    }
                    .font(.title3.weight(.semibold))
                    Text("数字是偏保守的估算；进废纸篓的部分，清空废纸篓后才释放。")
                        .foregroundStyle(.secondary)
                    Text("扫描时间：\(report.startedAt.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                    if report.configProblem != nil {
                        Label("配置文件无效，已停用所有清理", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    if let problem = report.usageProblem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
            }
            ForEach(CleanTier.allCases, id: \.self) { tier in
                let results = report.results.filter { $0.rule.tier == tier && !isEmpty($0) }
                if !results.isEmpty {
                    Section {
                        ForEach(results) { RuleRow(result: $0, keepPaths: report.keepPaths) }
                    } header: {
                        TierHeader(tier: tier, reclaimableBytes: report.reclaimableBytes(in: tier))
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

private extension CleanTier {
    /// 直接删除和进废纸篓用不同的图标和颜色，一眼能分清
    var symbol: (name: String, color: Color) {
        switch self {
        case .rebuildable: ("xmark.bin.fill", .red)
        case .leftovers: ("trash.fill", .green)
        case .yourCall: ("questionmark.circle", .blue)
        case .viewOnly: ("eye", .secondary)
        }
    }

    var outcome: String {
        switch self {
        case .rebuildable: "直接删除"
        case .leftovers: "移入废纸篓"
        case .yourCall: "由你决定"
        case .viewOnly: "只显示"
        }
    }
}

private struct TierHeader: View {
    let tier: CleanTier
    let reclaimableBytes: Int64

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
            Spacer()
            if tier != .viewOnly {
                Text("小计 \(reclaimableBytes.formattedSize)")
                    .monospacedDigit()
            }
        }
    }
}

private struct RuleRow: View {
    let result: RuleResult
    let keepPaths: [RelativePath]
    @Environment(CleanModel.self) private var clean
    @State private var isExpanded: Bool

    init(result: RuleResult, keepPaths: [RelativePath]) {
        self.result = result
        self.keepPaths = keepPaths
        _isExpanded = State(initialValue: result.rule.tier == .yourCall && result.items.contains { $0.state == .ready })
    }

    private func selection(_ item: ScanItem) -> Binding<Bool> {
        Binding(get: { clean.isSelected(item, tier: result.rule.tier) }, set: { clean.select(item, $0) })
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
            if !result.reasons.isEmpty {
                let waiting = result.waitingBytes
                return result.reasons.map(\.message).joined(separator: "；") + (waiting > 0 ? "，退出后约可释放 \(waiting.formattedSize)" : "")
            }
            let skipped = result.items.count { $0.state == .blocked }
            return (ready.isEmpty ? "没有可清理的" : "预计释放 " + ready.reduce(0) { $0 + $1.reclaimableBytes }.formattedSize)
                + (skipped > 0 ? "，跳过 \(skipped) 项" : "")
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(result.items) { ItemRow(item: $0, tier: result.rule.tier, isKeptByUser: !$0.paths.isEmpty && $0.paths.allSatisfy(keepPaths.contains)) }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                let ready = result.items.filter { $0.state == .ready }
                if !ready.isEmpty {
                    // 整条规则一起勾选；只勾了一部分时显示为横线
                    Toggle(sources: ready.map(selection), isOn: \.self) { Text("勾选\(result.rule.title)的全部") }
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                }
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
    /// 是用户自己设的保留，可以取消
    let isKeptByUser: Bool
    @Environment(CleanModel.self) private var clean
    @Environment(ScanModel.self) private var scan

    private var symbol: (name: String, color: Color, label: String) {
        switch item.state {
        case .ready: (tier.symbol.name, tier.symbol.color, tier.outcome)
        case .kept: ("lock.fill", .secondary, "保留")
        case .blocked: ("minus.circle.fill", .orange, "跳过")
        case .reportOnly: ("eye", .secondary, "只显示")
        }
    }

    private var size: String {
        guard !item.manifests.isEmpty else { return "" }
        let allocated = (item.isSizeComplete ? "占用 " : "至少占用 ") + item.allocatedBytes.formattedSize
        // 两个数字口径不同，显示出来有差别时都写。跳过的不会释放，只写占用。
        guard item.state == .ready, item.reclaimableBytes.formattedSize != item.allocatedBytes.formattedSize else { return allocated }
        return allocated + "，预计释放 " + item.reclaimableBytes.formattedSize
    }

    /// 两天内的加上“几小时前”
    private static func describe(_ date: Date) -> String {
        let text = date.formatted(date: .abbreviated, time: .shortened)
        return date.timeIntervalSinceNow > -48 * 3600 ? text + "（\(date.formatted(.relative(presentation: .numeric)))）" : text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if item.state == .ready {
                Toggle(isOn: Binding(get: { clean.isSelected(item, tier: tier) }, set: { clean.select(item, $0) })) { Text("勾选\(item.name)") }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
            }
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
                // 多久没动过，是决定要不要清的重要依据，也能看出为什么算“最近刚变动过”
                if tier != .viewOnly, let date = item.latestChange {
                    Text("最近变动：\(Self.describe(date))")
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
            if isKeptByUser {
                Button("取消保留") { scan.setKept(item, false) }
            } else if tier != .viewOnly, item.state == .ready {
                Button("始终保留") { scan.setKept(item, true) }
                    .help("以后扫描都不再列为可清理，随时可以取消")
            }
        }
        .controlSize(.small)
    }
}

extension Int64 {
    var formattedSize: String { formatted(.byteCount(style: .file)) }
}
