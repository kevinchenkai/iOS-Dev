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
    /// 进度消息各自独立送达，可能乱序，也可能来自上一次扫描；只接受本次扫描里更靠后的
    private var scanID = 0
    private var lastStep = -1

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
                phase = .finished(report)
            } catch is CancellationError {
                phase = .idle
            } catch {
                phase = .failed("\(error)")
            }
            task = nil
        }
    }

    func cancel() {
        task?.cancel()
    }

    @concurrent
    private nonisolated static func scan(onProgress: @escaping @Sendable (Int, CleanRule) -> Void) async throws -> ScanReport {
        try await CleanScanner(environment: .live()).scan(onProgress: onProgress)
    }

    private func showProgress(_ title: String, step: Int, of id: Int) {
        guard isScanning, id == scanID, step > lastStep else { return }
        lastStep = step
        phase = .scanning(title)
    }
}
