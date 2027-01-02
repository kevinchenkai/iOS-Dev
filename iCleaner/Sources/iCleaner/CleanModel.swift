import CleanCore
import Foundation
import Observation

/// 勾选、演练、确认和执行。真正动手只从这里发起，而且必须先演练、再由用户点确认。
@MainActor
@Observable
final class CleanModel {
    static let shared = CleanModel()

    enum Phase {
        case idle
        case rehearsing(String)
        case confirming(CleanReport)
        case cleaning(String)
        case done(CleanReport)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var isStopping = false
    /// 这次要处理的项，确认界面里还可以取消勾选
    private(set) var items: [ScanItem] = []
    /// 用户改动过的勾选；没改过的按分档的默认值
    private var choices: [ScanItem.ID: Bool] = [:]
    private var task: Task<Void, Never>?
    /// 进度消息各自独立送达，可能乱序，也可能来自上一批；只接受这一批里更靠后的
    private var runID = 0
    private var lastStep = -1

    var isPresented: Bool {
        if case .idle = phase { false } else { true }
    }

    var isCleaning: Bool {
        if case .cleaning = phase { true } else { false }
    }

    // MARK: 勾选

    func isSelected(_ item: ScanItem, tier: CleanTier) -> Bool {
        item.state == .ready && tier.action != .reportOnly && choices[item.id] ?? tier.selectedByDefault
    }

    func select(_ item: ScanItem, _ isOn: Bool) { choices[item.id] = isOn }

    func deselect(_ items: [ScanItem]) { for item in items { choices[item.id] = false } }

    func selection(in report: ScanReport) -> [ScanItem] {
        report.results.flatMap { result in result.items.filter { isSelected($0, tier: result.rule.tier) } }
    }

    // MARK: 演练

    func rehearse(_ items: [ScanItem]) {
        guard task == nil, !items.isEmpty else { return }
        self.items = items
        phase = .rehearsing("")
        start { model in
            let report = try await Self.run(items, mode: .rehearsal) { [id = model.runID] in model.showProgress($0, $1, of: items.count, run: id) }
            model.phase = report.wasCancelled ? .idle : .confirming(report)
        }
    }

    // MARK: 执行

    /// 只处理演练通过、而且仍然勾选的项
    func confirm(_ approved: Set<ScanItem.ID>) {
        guard task == nil, case .confirming(let rehearsal) = phase else { return }
        let passed = Set(rehearsal.items.filter { $0.outcome == .wouldClean }.map(\.id))
        let items = items.filter { approved.contains($0.id) && passed.contains($0.id) }
        guard !items.isEmpty else { return }
        phase = .cleaning("")
        start { model in
            let report = try await Self.run(items, mode: .real) { [id = model.runID] in model.showProgress($0, $1, of: items.count, run: id) }
            model.choices = [:]
            model.phase = .done(report)
        }
    }

    /// 演练时立即停；执行时做完当前这一项再停
    func stop() {
        isStopping = true
        task?.cancel()
    }

    func close() {
        guard task == nil else { return }
        phase = .idle
        items = []
    }

    /// 等正在执行的这一批停下来
    func finishCurrentWork() async {
        stop()
        await task?.value
    }

    private func start(_ work: @escaping @MainActor (CleanModel) async throws -> Void) {
        isStopping = false
        runID += 1
        lastStep = -1
        task = Task {
            do { try await work(self) } catch { phase = .failed(Self.message(for: error)) }
            task = nil
            isStopping = false
        }
    }

    private func showProgress(_ index: Int, _ item: ScanItem, of count: Int, run: Int) {
        guard run == runID, index > lastStep else { return }
        lastStep = index
        let text = "\(item.name)（\(index + 1)/\(count)）"
        switch phase {
        case .rehearsing: phase = .rehearsing(text)
        case .cleaning: phase = .cleaning(text)
        default: break
        }
    }

    private nonisolated static func run(
        _ items: [ScanItem], mode: CleanExecutor.Mode, onProgress: @escaping @MainActor (Int, ScanItem) -> Void
    ) async throws -> CleanReport {
        try await CleanExecutor(environment: AppEnvironment.make()).run(items, mode: mode) { index, item in
            Task { @MainActor in onProgress(index, item) }
        }
    }

    static func message(for error: any Error) -> String {
        switch error {
        case CleanExecutor.StartError.notReleased: "真实清理还没有开放，没有处理任何内容。"
        case CleanExecutor.StartError.alreadyRunning: "另一批清理正在进行，没有处理任何内容。"
        case CleanExecutor.StartError.logUnavailable: "清理记录读不出来或写不进去，没有处理任何内容。"
        case is CancellationError: "已停止，没有处理任何内容。"
        default: "出错了，没有处理任何内容。"
        }
    }
}

/// App 里所有读取和清理共用的环境
enum AppEnvironment {
    static func make() throws -> CleanScanner.Environment { try .live() }

    /// 没有“完全磁盘访问权限”时用不了废纸篓
    static func hasTrashAccess() -> Bool { (try? CleanExecutor(environment: make()).hasTrashAccess) ?? true }

    /// 一种处理方式都没放行时，真实主目录只能演练
    static let canCleanForReal = (try? CleanExecutor(environment: make()).canCleanForReal) ?? false
}
