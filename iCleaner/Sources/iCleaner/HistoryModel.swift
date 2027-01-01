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
    private(set) var problem: String?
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
            await load()
            restoring = nil
            task = nil
        }
    }

    func dismissProblem() { problem = nil }

    /// 等正在放回的这一项做完
    func finishCurrentWork() async { await task?.value }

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
