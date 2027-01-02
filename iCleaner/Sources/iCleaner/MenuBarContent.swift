import AppKit
import SwiftUI

struct MenuBarContent: View {
    @Environment(DiskStatus.self) private var disk
    @Environment(\.openWindow) private var openWindow
    @AppStorage(DiskStatus.swapLimitKey) private var swapLimit = DiskStatus.defaultSwapLimit

    var body: some View {
        Text("剩余空间 \(disk.availableText)")
        if let swap = disk.swapBytes, disk.isSwapLarge(limit: swapLimit) { Text("交换文件 \(swap.formattedSize)，重启可以释放") }
        Button("刷新") { disk.refresh() }
        Divider()
        Button("打开 iCleaner") {
            openWindow(id: MainView.windowID)
            NSApp.activate()
        }
        Divider()
        Button("退出") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
