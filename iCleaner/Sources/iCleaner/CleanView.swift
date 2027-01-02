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
                    Button("重新扫描", systemImage: "arrow.clockwise") { model.start() }
                        .keyboardShortcut("r")
                        .help("重新扫描（⌘R）")
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            EmptyState(illustration: "empty-scan", symbol: "sparkles", title: "还没有扫描", text: "看看缓存和旧版本里有多少能清理。扫描只读取大小，不改动任何内容。") {
                Button("开始扫描") { model.start() }
                    .buttonStyle(.borderedProminent)
            }
        case .scanning(let title):
            VStack(spacing: 12) {
                ProgressView(value: model.progress)
                    .frame(width: 280)
                Text("正在扫描")
                    .font(.headline)
                Text(title.isEmpty ? " " : title)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            EmptyState(illustration: "", symbol: "exclamationmark.triangle", title: "扫描失败", text: message) {
                Button("重新扫描") { model.start() }
            }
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
            if items.isEmpty { Text("没有勾选").foregroundStyle(.secondary) }
            ForEach([CleanTier.rebuildable, .leftovers], id: \.self) { tier in
                let chosen = items.filter { actions[$0.ruleID] == tier.action }
                if !chosen.isEmpty {
                    Label {
                        Text("\(tier.outcome) \(chosen.count) 项，\(chosen.reduce(0) { $0 + $1.reclaimableBytes }.formattedSize)")
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: tier.symbol.name).foregroundStyle(tier.symbol.color)
                    }
                }
            }
            Spacer()
            Button("全不选") { clean.deselect(items) }
                .disabled(items.isEmpty)
            Button("清理…") { clean.rehearse(items) }
                .buttonStyle(.borderedProminent)
                .disabled(items.isEmpty)
                .help("先演练一遍并列出明细，确认后才会动手")
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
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
                VStack(alignment: .leading, spacing: 12) {
                    // 能不能撤销、什么时候释放都不同，不能加成一个数
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(CleanTier.allCases.filter { $0 != .viewOnly }, id: \.self) { tier in
                            TierFigure(tier: tier, bytes: report.reclaimableBytes(in: tier))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Text("数字是偏保守的估算，\(report.startedAt.formatted(date: .abbreviated, time: .shortened)) 扫描。进废纸篓的部分，清空废纸篓后才释放。")
                        .font(.callout)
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
                .padding(.vertical, 6)
            }
            .listRowSeparator(.hidden)
            ForEach(CleanTier.allCases, id: \.self) { tier in
                let results = report.results.filter { $0.rule.tier == tier && !isEmpty($0) }
                if !results.isEmpty {
                    Section {
                        ForEach(results) { RuleRow(result: $0, keepPaths: report.keepPaths) }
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

/// 某一档能清理多少，以及清了会怎样
private struct TierFigure: View {
    let tier: CleanTier
    let bytes: Int64

    private var consequence: String {
        switch tier {
        case .rebuildable: "无法撤销，需要时会重新下载"
        case .leftovers: "可以放回原处"
        case .yourCall: "默认不勾选，看过再决定"
        case .viewOnly: ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: tier.symbol.name)
                    .foregroundStyle(tier.symbol.color)
                Text(tier.outcome)
            }
            Text(bytes.formattedSize)
                .font(.title.weight(.semibold))
                .foregroundStyle(bytes > 0 ? .primary : .secondary)
            Text(consequence)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct TierHeader: View {
    let tier: CleanTier

    private var explanation: String {
        switch tier {
        case .rebuildable: "确认后直接删除，无法撤销"
        case .leftovers: "进废纸篓，可以放回原处"
        case .yourCall: "默认不勾选；清理时进废纸篓，可以放回原处"
        case .viewOnly: "不提供清理"
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("第 \(tier.rawValue) 档　\(tier.title)")
                .font(.headline)
                .foregroundStyle(.primary)
            Text(explanation)
                .fontWeight(.regular)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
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

    /// 右边的大小和它下面的说明。没有大小可写时只有说明
    private var summary: (size: String?, status: String?) {
        let ready = result.items.filter { $0.state == .ready }, skipped = result.items.count { $0.state == .blocked }
        switch result.access {
        case .permissionDenied: return (nil, "无法读取")
        case .disabled: return (nil, "已在配置里停用")
        case .notFound: return (nil, "不存在")
        case .blocked: return (nil, reasons(result.reasons))
        case .readable:
            if result.rule.tier == .viewOnly {
                if result.items.allSatisfy(\.manifests.isEmpty) { return (nil, result.items.flatMap(\.reasons).first?.message ?? "无法读取") }
                return (result.items.reduce(0) { $0 + $1.allocatedBytes }.formattedSize, result.items.allSatisfy(\.isSizeComplete) ? nil : "有内容读不到，实际更多")
            }
            // 等一等就行的，直接说什么时候可以
            if ready.isEmpty, let date = result.readyAfter { return (nil, "跳过 \(skipped) 项，\(date.formattedMoment) 以后可以清理") }
            // 整条规则被拦下时直接说原因，不用展开才看得到
            if !result.reasons.isEmpty {
                let waiting = result.waitingBytes
                return (nil, reasons(result.reasons) + (waiting > 0 ? "，退出后约可释放 \(waiting.formattedSize)" : ""))
            }
            if ready.isEmpty { return (nil, skipped > 0 ? "暂时没有可清理的，跳过 \(skipped) 项" : "没有可清理的") }
            return (ready.reduce(0) { $0 + $1.reclaimableBytes }.formattedSize, "\(ready.count) 项" + (skipped > 0 ? "，跳过 \(skipped) 项" : ""))
        }
    }

    private func reasons(_ reasons: [BlockReason]) -> String { reasons.map(\.message).joined(separator: "；") }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            // 位置都一样，写一次就够；不在这个目录下面的才在各自那一行写全
            Text("位置：\(result.rule.root.displayPath)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            ForEach(result.items) { ItemRow(item: $0, rule: result.rule, isKeptByUser: !$0.paths.isEmpty && $0.paths.allSatisfy(keepPaths.contains)) }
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
                Spacer(minLength: 16)
                VStack(alignment: .trailing, spacing: 2) {
                    if let size = summary.size {
                        Text(size)
                            .fontWeight(.medium)
                            .foregroundStyle(result.rule.tier == .viewOnly ? .secondary : .primary)
                    }
                    if let status = summary.status {
                        Text(status)
                            .font(summary.size == nil ? .callout : .caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .monospacedDigit()
            }
            .padding(.vertical, 3)
        }
    }
}

private struct ItemRow: View {
    let item: ScanItem
    let rule: CleanRule
    /// 是用户自己设的保留，可以取消
    let isKeptByUser: Bool
    @Environment(CleanModel.self) private var clean
    @Environment(ScanModel.self) private var scan

    private var tier: CleanTier { rule.tier }

    /// 看名称就知道在哪的不用再写
    private var unusualPaths: [RelativePath] {
        item.paths.filter { $0.description != rule.root.description + "/" + item.name }
    }

    /// 能勾选的不用再标
    private var symbol: (name: String, color: Color, label: String)? {
        switch item.state {
        case .ready: nil
        case .kept: ("lock.fill", .secondary, "保留")
        // 不能用减号：看着像勾选框，会以为点了就能选上
        case .blocked: item.remedy == nil ? ("exclamationmark.circle", .secondary, "跳过") : ("clock", .secondary, "暂时跳过")
        case .reportOnly: ("eye", .secondary, "只显示")
        }
    }

    /// 现在勾不了的，告诉用户怎样才能勾
    private var advice: String? {
        item.remedy.map { remedy in
            (remedy.needsQuit ? "先退出正在使用它的程序，" : "") + (remedy.after.map { "\($0.formattedMoment) 以后" } ?? "再") + "重新扫描，就可以勾选"
                + (remedy.after == nil ? "" : "。中间又用到的话会往后延")
        }
    }

    private var size: String {
        guard !item.manifests.isEmpty else { return "" }
        let allocated = (item.isSizeComplete ? "" : "至少 ") + item.allocatedBytes.formattedSize
        // 两个数字口径不同，显示出来有差别时都写。跳过的不会释放，只写占用。
        guard item.state == .ready, item.reclaimableBytes.formattedSize != item.allocatedBytes.formattedSize else { return allocated }
        return "占用 \(allocated)，预计释放 \(item.reclaimableBytes.formattedSize)"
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
            if let symbol {
                Image(systemName: symbol.name)
                    .foregroundStyle(symbol.color)
                    .accessibilityLabel(symbol.label)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ForEach(unusualPaths, id: \.self) { path in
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
                    Text((item.state == .blocked ? "跳过的原因：" : "") + item.reasons.map(\.message).joined(separator: "；"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let advice {
                    Text(advice)
                        .font(.caption.weight(.medium))
                }
            }
            .textSelection(.enabled)
            Spacer()
            Text(size)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if isKeptByUser { Button("取消保留") { scan.setKept(item, false) } }
            Menu("更多", systemImage: "ellipsis") {
                if !isKeptByUser, tier != .viewOnly, item.state == .ready {
                    Button("始终保留，以后不再列为可清理") { scan.setKept(item, true) }
                }
                if let path = item.paths.first { Button("在访达中显示") { Finder.reveal(path) } }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
            .fixedSize()
            .disabled(item.paths.isEmpty)
        }
        .controlSize(.small)
    }
}
