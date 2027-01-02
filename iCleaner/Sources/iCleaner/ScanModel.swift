import CleanCore
import Foundation
import Observation

@MainActor
@Observable
final class ScanModel {
    enum Phase {
        case idle
        case scanning(String)
        case finished(ScanReport)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?
    /// 重新扫描中途停止时，回到上一次的结果
    private var lastReport: ScanReport?
    /// 进度消息各自独立送达，可能乱序，也可能来自上一次扫描；只接受本次扫描里更靠后的
    private var scanID = 0
    private var lastStep = -1

    /// 现在有效的扫描结果。正在重新扫描时是上一次的
    var report: ScanReport? { if case .failed = phase { nil } else { lastReport } }
    /// 扫描到第几成
    var progress: Double { Double(lastStep + 1) / Double(RuleCatalog.all.count) }

    var isScanning: Bool {
        if case .scanning = phase { true } else { false }
    }

    func start() {
        guard task == nil else { return }
        scanID += 1
        lastStep = -1
        phase = .scanning("")
        let id = scanID
        task = Task {
            do {
                let report = try await Self.scan { step, rule in
                    Task { @MainActor [weak self] in self?.showProgress(rule.title, step: step, of: id) }
                }
                try Task.checkCancellation()
                lastReport = report
                phase = .finished(report)
            } catch is CancellationError {
                phase = lastReport.map(Phase.finished) ?? .idle
            } catch {
                phase = .failed(Self.message(for: error))
            }
            task = nil
        }
    }

    /// 始终保留或取消保留，写进配置后重新扫描
    private(set) var keepProblem: String?
    private var saving: Task<Void, Never>?

    /// 连着点几项时依次保存，每次都用最新的设置重新扫描
    func setKept(_ item: ScanItem, _ isKept: Bool) {
        let previous = saving
        saving = Task {
            await previous?.value
            do {
                try await Self.save(item.paths, isKept: isKept)
                task?.cancel()
                await task?.value
                start()
            } catch {
                keepProblem = switch error {
                case RuleConfig.Invalid.tooLarge: "保留的路径太多，配置文件放不下了，没有修改。"
                case is RuleConfig.Invalid: "现有的配置文件有问题，没有修改。"
                case FileSystemError.changed: "配置文件刚被别的程序改过，没有修改。请再试一次。"
                default: "配置文件写不进去。"
                }
            }
        }
    }

    @concurrent
    private nonisolated static func save(_ paths: [RelativePath], isKept: Bool) async throws {
        let home = try AppEnvironment.make().home
        if isKept { try RuleConfig.keep(paths, in: home) } else { try RuleConfig.stopKeeping(paths, in: home) }
    }

    func dismissKeepProblem() { keepProblem = nil }

    func cancel() {
        task?.cancel()
    }

    /// 原始错误里可能带完整路径，不直接显示
    private static func message(for error: any Error) -> String {
        switch error {
        case CleanScanner.ScanError.cloudProtectionUnavailable: "无法关闭云端文件的自动下载。为避免扫描触发下载，这次没有扫描。"
        default: "扫描没有完成，请再试一次。"
        }
    }

    @concurrent
    private nonisolated static func scan(onProgress: @escaping @Sendable (Int, CleanRule) -> Void) async throws -> ScanReport {
        try await CleanScanner(environment: AppEnvironment.make()).scan(onProgress: onProgress)
    }

    private func showProgress(_ title: String, step: Int, of id: Int) {
        guard isScanning, id == scanID, step > lastStep else { return }
        lastStep = step
        phase = .scanning(title)
    }
}
