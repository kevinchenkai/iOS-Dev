import CleanCore
import Foundation
import Observation

/// 空间统计，“大目录”和“空间增长”共用。只读主目录，结果存在 iCleaner 自己的数据目录里
@MainActor
@Observable
final class SpaceModel {
    private(set) var history: SpaceHistory?
    /// 正在统计时，当前看到哪里
    private(set) var progress: String?
    private(set) var problem: String?
    /// 和哪一次比，不选就是上一次
    var baseline: Date?
    private var task: Task<Void, Never>?
    /// 进度消息各自独立送达，可能乱序，也可能来自上一次；只接受这一次里更靠后的
    private var scanID = 0
    private var lastStep = -1

    var isScanning: Bool { progress != nil }
    var latest: SpaceSnapshot? { history?.snapshots.first }
    var earlier: [SpaceSnapshot] { Array(history?.snapshots.dropFirst() ?? []) }
    var compared: SpaceSnapshot? { earlier.first { $0.takenAt == baseline } ?? earlier.first }
    var growth: SpaceGrowth? { compared.flatMap { old in latest.flatMap { SpaceGrowth(from: old, to: $0) } } }

    func load() async {
        guard history == nil, !isScanning else { return }
        do { history = try await Self.read() } catch {
            history = SpaceHistory.empty
            problem = "以前的统计读不出来，没有改动它们。"
        }
    }

    func start() {
        guard task == nil else { return }
        scanID += 1
        lastStep = -1
        progress = ""
        let id = scanID
        task = Task {
            do {
                let (history, isSaved) = try await Self.scan { step, folder in
                    Task { @MainActor [weak self] in self?.show(folder, step: step, of: id) }
                }
                self.history = history
                baseline = nil
                if !isSaved { problem = "这次的统计没能存下来，退出 App 后就没有了，下次不能拿来对比。" }
            } catch is CancellationError {
            } catch CleanScanner.ScanError.cloudProtectionUnavailable {
                problem = "无法关闭云端文件的自动下载。为避免触发下载，这次没有统计。"
            } catch {
                problem = "统计没有完成，请再试一次。"
            }
            progress = nil
            task = nil
        }
    }

    func cancel() { task?.cancel() }
    func dismissProblem() { problem = nil }

    private func show(_ folder: String, step: Int, of id: Int) {
        guard isScanning, id == scanID, step > lastStep else { return }
        lastStep = step
        progress = folder
    }

    @concurrent
    private nonisolated static func read() async throws -> SpaceHistory { try SpaceHistory.load(from: AppEnvironment.make().home) }

    @concurrent
    private nonisolated static func scan(onProgress: @escaping @Sendable (Int, String) -> Void) async throws -> (SpaceHistory, isSaved: Bool) {
        let home = try AppEnvironment.make().home
        let snapshot = try await SpaceScanner(home: home).scan(onProgress: onProgress)
        do {
            try SpaceHistory.save(snapshot, in: home)
            return (try SpaceHistory.load(from: home), true)
        } catch {
            return (((try? SpaceHistory.load(from: home)) ?? .empty).adding(snapshot), false)
        }
    }
}
