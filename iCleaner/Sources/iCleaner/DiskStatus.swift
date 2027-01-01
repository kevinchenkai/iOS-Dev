import CleanCore
import Foundation
import Observation

/// 剩余空间，供主窗口和菜单栏共用。每分钟只读刷新一次。
@MainActor
@Observable
final class DiskStatus {
    private(set) var space: VolumeSpace?

    init() {
        refresh()
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                self.refresh()
            }
        }
    }

    func refresh() {
        space = try? VolumeSpace.read(at: .homeDirectory)
    }

    /// 读不到时明确显示“无法读取”，不显示 0
    var availableText: String {
        guard let space else { return "无法读取" }
        return space.availableBytes.formatted(.byteCount(style: .file))
    }
}
