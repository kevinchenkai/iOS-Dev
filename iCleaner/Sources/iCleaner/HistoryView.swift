import CleanCore
import SwiftUI

/// 清理记录，来自审计日志。进了废纸篓的可以放回原处
struct HistoryView: View {
    @State private var history: CleanHistory?
    @State private var problem: String?
    @State private var restoring: String?

    var body: some View {
        content
            .task { await load() }
            .toolbar {
                Button("刷新", systemImage: "arrow.clockwise") { Task { await load() } }
            }
            .alert("放回原处", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("好") { problem = nil }
            } message: {
                Text(problem ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        if let history {
            if history.batches.isEmpty && history.damaged.isEmpty {
                ContentUnavailableView("还没有清理过", systemImage: "clock.arrow.circlepath", description: Text("每次清理都会在这里留下记录，保留 90 天。"))
            } else {
                List {
                    ForEach(history.batches) { batch in
                        Section {
                            ForEach(batch.entries) { row($0) }
                        } header: {
                            header(batch)
                        }
                    }
                    if !history.damaged.isEmpty {
                        Section("读不懂的记录") {
                            ForEach(history.damaged, id: \.self) { Text($0).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        }
    }

    private func row(_ entry: CleanHistory.Entry) -> some View {
        HStack(alignment: .firstTextBaseline) {
            let symbol = entry.outcome?.symbol ?? ("questionmark.circle.fill", Color.orange)
            Image(systemName: symbol.0)
                .foregroundStyle(symbol.1)
            VStack(alignment: .leading, spacing: 2) {
                ItemSummary(item: entry.item)
                Text([entry.isRestored ? "已放回原处" : entry.outcome?.title, entry.message].compactMap(\.self).joined(separator: "："))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let note = note(entry) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            if entry.canRestore {
                Button("放回原处") { Task { await restore(entry) } }
                    .disabled(restoring != nil)
            }
        }
    }

    private func note(_ entry: CleanHistory.Entry) -> String? {
        switch entry.recovery {
        case .possible: "在废纸篓里叫：" + entry.moves.map(\.trashName).joined(separator: "、")
        case .lost: "有内容已经不在废纸篓里，不能放回"
        case .unknown: "看不到东西现在在哪，可能没有权限"
        case .nothing, .done: nil
        }
    }

    private func load() async {
        history = await Self.read()
        if history == nil { history = CleanHistory.empty; problem = "清理记录读不出来。" }
    }

    @concurrent
    private nonisolated static func read() async -> CleanHistory? {
        try? CleanHistory.load(from: AppEnvironment.make().home)
    }

    private func restore(_ entry: CleanHistory.Entry) async {
        restoring = entry.id
        defer { restoring = nil }
        do {
            let report = try await CleanExecutor(environment: AppEnvironment.make()).restore(entry)
            let logNote = report.logFailed ? "清理记录写不进去，这次的结果没有记下来。" : nil
            switch report.items[0].outcome {
            case .restored: problem = logNote.map { "已经放回原处，不用再放一次。" + $0 }
            case .partial: problem = "只放回了一部分：" + (report.items[0].message ?? "") + "。" + (logNote ?? "")
            case let outcome: problem = "没有放回：" + (report.items[0].message ?? outcome.title) + "。" + (logNote ?? "")
            }
        } catch {
            problem = CleanModel.message(for: error)
        }
        await load()
    }
}
