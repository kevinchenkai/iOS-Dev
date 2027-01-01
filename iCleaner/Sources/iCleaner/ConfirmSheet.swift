import CleanCore
import SwiftUI

/// 演练 → 确认 → 执行 → 结果，都在这一个面板里
struct ConfirmSheet: View {
    @Environment(CleanModel.self) private var model
    @Environment(ScanModel.self) private var scan
    @Environment(DiskStatus.self) private var disk
    /// 在这里取消勾选的
    @State private var excluded: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
                .padding()
        }
        .frame(width: 640, height: 520)
        .interactiveDismissDisabled()
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle: Color.clear
        case .rehearsing(let text): working("正在演练，不会改动任何文件", text)
        case .cleaning(let text): working("正在清理", text)
        case .failed(let message): ContentUnavailableView("没有开始", systemImage: "exclamationmark.triangle", description: Text(message))
        case .confirming(let report): confirmation(report)
        case .done(let report): ResultList(report: report)
        }
    }

    private func working(_ title: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            ProgressView()
            Text(title)
                .font(.headline)
            Text(text.isEmpty ? " " : text)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(32)
    }

    private func passed(_ report: CleanReport) -> [CleanReport.Item] { report.items.filter { $0.outcome == .wouldClean } }
    private func approved(_ report: CleanReport, _ action: CleanAction? = nil) -> [CleanReport.Item] {
        passed(report).filter { !excluded.contains($0.id) && (action == nil || $0.item.action == action) }
    }

    private func confirmation(_ report: CleanReport) -> some View {
        List {
            VStack(alignment: .leading, spacing: 4) {
                Text("确认要清理的内容")
                    .font(.title3.weight(.semibold))
                Text("已经演练过一遍，没有改动任何文件。点下面的按钮才会动手，动手前每一项还会再核对一次。")
                    .foregroundStyle(.secondary)
            }
            if report.items.contains(where: { $0.outcome == .skipped && $0.item.action == .trash }), !AppEnvironment.hasTrashAccess() {
                TrashAccessHint()
            }
            section("直接删除，无法撤销", symbol: "xmark.bin.fill", color: .red, passed(report).filter { $0.item.action == .delete })
            section("移入废纸篓，可以放回", symbol: "trash.fill", color: .green, passed(report).filter { $0.item.action == .trash })
            let skipped = report.items.filter { $0.outcome != .wouldClean }
            if !skipped.isEmpty {
                Section("这次不会处理") {
                    ForEach(skipped) { OutcomeRow(item: $0) }
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, symbol: String, color: Color, _ items: [CleanReport.Item]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    Toggle(isOn: Binding(
                        get: { !excluded.contains(item.id) },
                        set: { if $0 { excluded.remove(item.id) } else { excluded.insert(item.id) } }
                    )) {
                        ItemSummary(item: item.item)
                    }
                    .toggleStyle(.checkbox)
                }
            } header: {
                HStack {
                    Label(title, systemImage: symbol)
                        .foregroundStyle(color)
                    Spacer()
                    Text("已勾选 \(items.filter { !excluded.contains($0.id) }.reduce(0) { $0 + $1.item.reclaimableBytes }.formattedSize)")
                        .monospacedDigit()
                }
                .font(.headline)
            }
        }
    }

    private func confirmTitle(_ report: CleanReport) -> String {
        let parts = [(CleanAction.delete, "直接删除"), (.trash, "移入废纸篓")].compactMap { action, verb in
            let count = approved(report, action).count
            return count > 0 ? "\(verb) \(count) 项" : nil
        }
        if passed(report).isEmpty { return "没有可以清理的" }
        return parts.isEmpty ? "没有勾选" : parts.joined(separator: "，")
    }

    @ViewBuilder private var footer: some View {
        HStack {
            switch model.phase {
            case .rehearsing, .cleaning:
                if model.isStopping { Text("做完当前这一项就停").foregroundStyle(.secondary) }
                Spacer()
                Button("停止") { model.stop() }
                    .disabled(model.isStopping)
            case .confirming(let report):
                if !AppEnvironment.canCleanForReal {
                    Label("演练完成。真实清理要等评审通过后才开放。", systemImage: "lock.fill")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消", role: .cancel) { model.close() }
                    .keyboardShortcut(.cancelAction)
                // 不设成回车键的默认按钮，避免误触
                Button(confirmTitle(report)) { model.confirm(Set(approved(report).map(\.id))) }
                    .buttonStyle(.borderedProminent)
                    .tint(approved(report, .delete).isEmpty ? .accentColor : .red)
                    .disabled(approved(report).isEmpty || !AppEnvironment.canCleanForReal)
            case .done:
                Spacer()
                Button("完成") {
                    model.close()
                    disk.refresh()
                    scan.start()
                }
                .keyboardShortcut(.defaultAction)
            case .failed, .idle:
                Spacer()
                Button("关闭") { model.close() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct ItemSummary: View {
    let item: AuditLine.Item

    /// 两个数字口径不同，显示出来有差别时都写
    private var size: String {
        let allocated = item.allocatedBytes.formattedSize, reclaimable = item.reclaimableBytes.formattedSize
        return "占用 \(allocated)" + (reclaimable == allocated ? "" : "，预计释放 \(reclaimable)")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(item.title)　\(item.name)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                ForEach(item.paths, id: \.self) { path in
                    Text(path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                }
            }
            Spacer()
            Text(size)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

/// 结果说明。出错时里面可能有要核对的位置，所以能选中复制
struct OutcomeText: View {
    let outcome: CleanOutcome?
    let message: String?
    let removedFiles: Int

    var body: some View {
        // 全部删完时文件数没有用处，只删了一部分时才要知道
        let count = outcome == .partial && removedFiles > 0 ? "已删除 \(removedFiles) 个文件" : nil
        Text([outcome?.title, count, message].compactMap(\.self).joined(separator: "："))
            .font(.caption)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
    }
}

struct OutcomeRow: View {
    let item: CleanReport.Item

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: item.outcome.symbol.name)
                .foregroundStyle(item.outcome.symbol.color)
            VStack(alignment: .leading, spacing: 2) {
                ItemSummary(item: item.item)
                OutcomeText(outcome: item.outcome, message: item.message, removedFiles: item.removedFiles)
            }
        }
    }
}

private struct ResultList: View {
    let report: CleanReport

    private var title: (text: String, color: Color) {
        let outcomes = Set(report.items.map(\.outcome))
        if outcomes.contains(.partial) { return ("有些项只完成了一部分，请看明细", .orange) }
        if outcomes.contains(.failed) { return ("有些项没有成功，请看明细", .orange) }
        return (outcomes.isSubset(of: [.deleted, .trashed]) ? "全部完成" : "已结束，有些项没有处理", .primary)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.text)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(title.color)
                    if report.wasCancelled { Text("你中途停止了，后面的没有处理。") }
                    if report.logFailed {
                        Label("清理记录写不进去，后面的没有处理。", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    if let before = report.availableBefore, let after = report.availableAfter {
                        Text("剩余空间：\(before.formattedSize) → \(after.formattedSize)")
                            .monospacedDigit()
                    }
                    if report.items.contains(where: { $0.outcome == .trashed }) {
                        Text("废纸篓里的要清空后才释放空间；想找回，可以在“清理记录”里放回原处。")
                    }
                }
                .foregroundStyle(.secondary)
            }
            Section("明细") {
                ForEach(report.items) { OutcomeRow(item: $0) }
            }
        }
    }
}

extension CleanOutcome {
    var title: String {
        switch self {
        case .wouldClean: "可以清理"
        case .trashed: "已移入废纸篓"
        case .deleted: "已直接删除"
        case .restored: "已放回原处"
        case .skipped: "已跳过"
        case .failed: "没有成功"
        case .partial: "只完成了一部分"
        case .notStarted: "没有处理"
        }
    }

    var symbol: (name: String, color: Color) {
        switch self {
        case .wouldClean, .trashed, .deleted, .restored: ("checkmark.circle.fill", .green)
        case .skipped, .notStarted: ("minus.circle.fill", .secondary)
        case .failed, .partial: ("exclamationmark.triangle.fill", .orange)
        }
    }
}
