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

    var isScanning: Bool {
        if case .scanning = phase { true } else { false }
    }

    func start() {
        guard task == nil else { return }
        phase = .scanning("")
        task = Task {
            do {
                let scanner = CleanScanner(environment: try .live())
                let report = try await scanner.scan { rule in
                    Task { @MainActor [weak self] in self?.showProgress(rule.title) }
                }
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

    /// 进度消息可能晚于结果到达，只在扫描中更新
    private func showProgress(_ title: String) {
        if isScanning { phase = .scanning(title) }
    }
}
