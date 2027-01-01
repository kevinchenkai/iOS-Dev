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

    /// 有内容或读取出了问题的规则；不存在、为空的只在末尾汇总
    private func results(_ action: CleanAction) -> [RuleResult] {
        report.results.filter { $0.rule.action == action && !isEmpty($0) }
    }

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
                    Text("预计可释放 \(report.reclaimableBytes.formattedSize)")
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                    Text("偏保守的估算。清理功能在下一阶段加入，现在只能查看。")
                        .foregroundStyle(.secondary)
                    if report.configProblem != nil {
                        Label("配置文件无效，已停用所有清理", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)
            }
            section("进废纸篓（可找回）", results(.trash))
            section("直接删除（无法撤销）", results(.delete))
            section("只报告，不清理", results(.reportOnly))

            let empty = report.results.filter(isEmpty)
            if !empty.isEmpty {
                Section("没有内容") {
                    Text(empty.map(\.rule.title).joined(separator: "、"))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ results: [RuleResult]) -> some View {
        if !results.isEmpty {
            Section(title) {
                ForEach(results) { RuleRow(result: $0) }
            }
        }
    }
}

private struct RuleRow: View {
    let result: RuleResult
    @State private var isExpanded: Bool

    init(result: RuleResult) {
        self.result = result
        _isExpanded = State(initialValue: result.items.contains { $0.state == .ready })
    }

    private var summary: String {
        switch result.access {
        case .permissionDenied: "无法读取"
        case .disabled: "已在配置里停用"
        case .blocked: result.reasons.map(\.message).joined(separator: "；")
        case .notFound: "不存在"
        case .readable:
            if result.rule.action == .reportOnly {
                "占用 " + result.items.reduce(0) { $0 + $1.allocatedBytes }.formattedSize
            } else if result.items.contains(where: { $0.state == .ready }) {
                "可释放 " + result.items.filter { $0.state == .ready }.reduce(0) { $0 + $1.reclaimableBytes }.formattedSize
            } else {
                "没有可清理的"
            }
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(result.items) { ItemRow(item: $0) }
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
            }
        }
    }
}

private struct ItemRow: View {
    let item: ScanItem

    private var symbol: (name: String, color: Color, label: String) {
        switch item.state {
        case .ready: ("checkmark.circle.fill", .green, "可清理")
        case .kept: ("lock.fill", .secondary, "保留")
        case .blocked: ("minus.circle.fill", .orange, "跳过")
        case .reportOnly: ("eye", .secondary, "只显示")
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: symbol.name)
                .foregroundStyle(symbol.color)
                .accessibilityLabel(symbol.label)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .textSelection(.enabled)
                if !item.reasons.isEmpty {
                    Text(item.reasons.map(\.message).joined(separator: "；"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !item.manifests.isEmpty {
                Text(item.allocatedBytes.formattedSize)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .help(item.paths.map(\.displayPath).joined(separator: "\n"))
    }
}

extension Int64 {
    var formattedSize: String { formatted(.byteCount(style: .file)) }
}
