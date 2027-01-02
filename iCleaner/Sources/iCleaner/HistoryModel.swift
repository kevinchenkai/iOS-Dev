import CleanCore
import Foundation
import Observation

/// 清理记录和“放回原处”。放在全局，切换页面或退出 App 时不会中断，结果也不会丢
@MainActor
@Observable
final class HistoryModel {
    static let shared = HistoryModel()

    private(set) var history: CleanHistory?
    /// 有记录因为没有权限而看不到现状
    private(set) var needsTrashAccess = false
    /// 正在放回的那一项
    private(set) var restoring: CleanHistory.Entry.ID?
    /// 一起放回时的进度；只放一项时为 nil
    private(set) var progress: (batch: CleanHistory.Batch.ID, done: Int, total: Int)?
    private(set) var problem: String?
    private var isStopping = false
    private var task: Task<Void, Never>?

    var isRestoring: Bool { task != nil }

    func load() async {
        guard let (history, needsTrashAccess) = await Self.read() else {
            history = history ?? .empty
            problem = "清理记录读不出来。"
            return
        }
        self.history = history
        self.needsTrashAccess = needsTrashAccess
    }

    func putBack(_ entry: CleanHistory.Entry) {
        guard task == nil else { return }
        restoring = entry.id
        task = Task {
            do { problem = Self.describe(try await CleanExecutor(environment: AppEnvironment.make()).restore(entry)) } catch { problem = CleanModel.message(for: error) }
            await finish()
        }
    }

    /// 一项一项放回，每项单独核对、单独记录。有一项放不回去时继续放其余的
    func putBackAll(_ batch: CleanHistory.Batch) {
        let entries = batch.entries.filter(\.canRestore)
        guard task == nil, !entries.isEmpty else { return }
        isStopping = false
        task = Task {
            var problems: [String] = [], done = 0
            for entry in entries where !isStopping {
                restoring = entry.id
                progress = (batch.id, done, entries.count)
                do {
                    let report = try await CleanExecutor(environment: AppEnvironment.make()).restore(entry)
                    if report.items[0].outcome == .restored { done += 1 }
                    if let text = Self.describe(report) { problems.append("\(entry.item.title) \(entry.item.name)：\(text)") }
                    // 记录写不进去就不再往下放
                    if report.logFailed { break }
                } catch {
                    // 拿不到锁、写不了记录这类问题，后面的也一样
                    problems.append(CleanModel.message(for: error))
                    break
                }
            }
            if !problems.isEmpty { problem = (["放回了 \(done) 项，共 \(entries.count) 项。"] + problems).joined(separator: "\n") }
            await finish()
        }
    }

    /// 放完当前这一项再停
    func stop() { isStopping = true }

    private func finish() async {
        await load()
        restoring = nil
        progress = nil
        task = nil
    }

    func dismissProblem() { problem = nil }

    /// 等正在放回的这一项做完，后面的不再放
    func finishCurrentWork() async {
        stop()
        await task?.value
    }

    /// 顺利放回时不用提示，返回 nil
    private static func describe(_ report: CleanReport) -> String? {
        let logNote = report.logFailed ? "清理记录写不进去，这次的结果没有记下来。" : nil
        let result = report.items[0]
        return switch result.outcome {
        case .restored: logNote.map { "已经放回原处，不用再放一次。" + $0 }
        case .partial: "只放回了一部分：" + (result.message ?? "") + "。" + (logNote ?? "")
        case let outcome: "没有放回：" + (result.message ?? outcome.title) + "。" + (logNote ?? "")
        }
    }

    @concurrent
    private nonisolated static func read() async -> (CleanHistory, Bool)? {
        guard let environment = try? AppEnvironment.make(), let history = try? CleanHistory.load(from: environment.home) else { return nil }
        let isHidden = history.batches.contains { $0.entries.contains { $0.recovery == .unknown } }
        return (history, isHidden && !CleanExecutor(environment: environment).hasTrashAccess)
    }
}
