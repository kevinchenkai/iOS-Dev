import CleanCore
import SwiftUI

/// 清理记录，来自审计日志。进了废纸篓的可以放回原处
struct HistoryView: View {
    @Environment(HistoryModel.self) private var model

    var body: some View {
        content
            .task { await model.load() }
            .toolbar {
                Button("刷新", systemImage: "arrow.clockwise") { Task { await model.load() } }
                    .keyboardShortcut("r")
                    .disabled(model.isRestoring)
            }
            .alert("放回原处", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.dismissProblem() } })) {
                Button("好") { model.dismissProblem() }
            } message: {
                Text(model.problem ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        if let history = model.history {
            if history.batches.isEmpty && history.damaged.isEmpty {
                EmptyState(illustration: "empty-history", symbol: "clock.arrow.circlepath", title: "还没有清理过", text: "每次清理都会在这里留下记录。移入废纸篓的，可以从这里放回原处。") {}
            } else {
                List {
                    ForEach(Self.groups(history.batches)) { group in
                        Section {
                            if group.batches.count > 1 {
                                DisclosureGroup {
                                    ForEach(group.entries) { row($0) }
                                } label: {
                                    Label {
                                        Text("放回了 \(group.entries.count) 项，共 \(group.entries.reduce(0) { $0 + $1.item.allocatedBytes }.formattedSize)")
                                    } icon: {
                                        Image(systemName: CleanOutcome.restored.symbol.name).foregroundStyle(CleanOutcome.restored.symbol.color)
                                    }
                                }
                            } else {
                                ForEach(group.entries) { row($0) }
                            }
                        } header: {
                            header(group.batches[0])
                        }
                    }
                    if !history.damaged.isEmpty {
                        Section("读不懂的记录") {
                            ForEach(history.damaged, id: \.self) { Text($0).foregroundStyle(.secondary) }
                        }
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if model.needsTrashAccess {
                        TrashAccessHint()
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(.bar)
                    }
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct Group: Identifiable {
        var batches: [CleanHistory.Batch]
        var id: CleanHistory.Batch.ID { batches[0].id }
        var entries: [CleanHistory.Entry] { batches.flatMap(\.entries) }
    }

    /// 每放回一项就有一份记录。挨着的、都顺利放回的合成一段，有问题的单独列出来
    private static func groups(_ batches: [CleanHistory.Batch]) -> [Group] {
        func isPlainRestore(_ batch: CleanHistory.Batch) -> Bool {
            batch.kind == .restore && batch.isFinished && batch.entries.allSatisfy { $0.outcome == .restored }
        }
        return batches.reduce(into: []) { groups, batch in
            if isPlainRestore(batch), let last = groups.last?.batches.last, isPlainRestore(last) {
                groups[groups.count - 1].batches.append(batch)
            } else {
                groups.append(Group(batches: [batch]))
            }
        }
    }

    private func header(_ batch: CleanHistory.Batch) -> some View {
        HStack {
            Text(batch.startedAt.formatted(date: .abbreviated, time: .shortened))
            Text(batch.kind == .restore ? "放回原处" : "清理")
            if !batch.isFinished { Text("中途退出").foregroundStyle(.orange) }
            if batch.wasCancelled { Text("中途停止").foregroundStyle(.secondary) }
            Spacer()
            if batch.kind == .clean, let before = batch.availableBefore, let after = batch.availableAfter {
                Text("剩余空间 \(before.formattedSize) → \(after.formattedSize)")
                    .monospacedDigit()
            }
            if let progress = model.progress, progress.batch == batch.id {
                Text("已放回 \(progress.done) / \(progress.total)")
                    .monospacedDigit()
                Button("停止") { model.stop() }
                    .help("放完当前这一项就停")
            } else if case let count = batch.entries.count(where: \.canRestore), count > 1 {
                Button("全部放回（\(count) 项）") { model.putBackAll(batch) }
                    .disabled(model.isRestoring)
            }
        }
        .controlSize(.small)
    }

    private func row(_ entry: CleanHistory.Entry) -> some View {
        HStack(alignment: .firstTextBaseline) {
            let symbol = entry.isRestored ? CleanOutcome.restored.symbol : entry.outcome?.symbol ?? (name: "questionmark.circle.fill", color: Color.orange)
            Image(systemName: symbol.name)
                .foregroundStyle(symbol.color)
            VStack(alignment: .leading, spacing: 2) {
                ItemSummary(item: entry.item)
                OutcomeText(outcome: entry.isRestored ? .restored : entry.outcome, message: entry.message, removedFiles: entry.removedFiles)
                if let note = note(entry) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            if model.restoring == entry.id {
                ProgressView()
                    .controlSize(.small)
            } else if entry.canRestore {
                Button("放回原处") { model.putBack(entry) }
                    .disabled(model.isRestoring)
            }
        }
    }

    private func note(_ entry: CleanHistory.Entry) -> String? {
        switch entry.recovery {
        case .possible:
            (entry.waiting.count < entry.moves.count ? "一部分已经在原处，其余的在废纸篓里叫：" : "在废纸篓里叫：") + entry.waiting.map(\.trashName).joined(separator: "、")
        case .lost: entry.wasRestored ? "当时已经放回，后来又有变化，现在不全在原处了" : "废纸篓清空过，或者有内容已经不在里面，不能放回"
        case .superseded: "后来又清理过同样的内容，以后来那条记录为准"
        case .unknown: "看不到东西现在在哪，可能没有“完全磁盘访问权限”"
        case .nothing, .done: nil
        }
    }
}

/// 没有权限用废纸篓时告诉用户怎么做
struct TrashAccessHint: View {
    private static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("iCleaner 还没有权限使用废纸篓")
                Text("在“系统设置 → 隐私与安全性 → 完全磁盘访问权限”里启用 iCleaner，再退出并重新打开 App。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Link("打开系统设置", destination: Self.settings)
        }
    }
}
