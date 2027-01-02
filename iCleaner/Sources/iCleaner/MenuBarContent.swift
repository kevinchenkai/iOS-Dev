import AppKit
import CleanCore
import SwiftUI

/// 菜单栏面板：看一眼剩余空间，需要时打开主窗口
struct MenuBarContent: View {
    @Environment(DiskStatus.self) private var disk
    @Environment(ScanModel.self) private var scan
    @Environment(SpaceModel.self) private var space
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DiskStatus.swapLimitKey) private var swapLimit = DiskStatus.defaultSwapLimit
    @State private var highlighted: DiskMap.Part?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(disk.availableText)
                    .font(.title.weight(.semibold))
                Text(highlighted.flatMap { part in map.map { "\($0.name(of: part)) \($0[part].formattedSize)" } } ?? "可用")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let map { DiskMapView(map: map, columns: 30, rows: 5, gap: 2, highlighted: $highlighted) }
            if let swap = disk.swapBytes, disk.isSwapLarge(limit: swapLimit) {
                Label { Text("交换文件 \(swap.formattedSize)，重启可以释放") } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.swap) }
                    .font(.callout)
            }
            HStack {
                Button("打开 iCleaner") {
                    dismiss()
                    openWindow(id: MainView.windowID)
                    NSApp.activate()
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 300)
        // 系统给的底是半透明的，桌面偏灰时灰色的格子会看不见
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            disk.refresh()
            await space.load()
        }
    }

    private var map: DiskMap? { disk.map(home: space.latest?.homeBytes, report: scan.report) }
}
