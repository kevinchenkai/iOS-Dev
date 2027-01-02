import CleanCore
import Foundation
import Observation

/// 剩余空间、交换文件和开机时间，供主窗口和菜单栏共用。每分钟只读刷新一次。
@MainActor
@Observable
final class DiskStatus {
    private(set) var space: VolumeSpace?
    private(set) var swapBytes: Int64?
    let bootDate = SystemStatus.bootDate()

    /// 交换文件超过这么多就提醒重启，单位 GB；0 表示不提醒
    static let swapLimitKey = "swapLimitGB"
    static let defaultSwapLimit = 4

    func isSwapLarge(limit: Int) -> Bool { limit > 0 && (swapBytes ?? 0) > Int64(limit) * 1_000_000_000 }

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
        swapBytes = SystemStatus.swapBytes()
    }

    /// 读不到时明确显示“无法读取”，不显示 0
    var availableText: String {
        guard let space else { return "无法读取" }
        return space.availableBytes.formattedSize
    }
}
