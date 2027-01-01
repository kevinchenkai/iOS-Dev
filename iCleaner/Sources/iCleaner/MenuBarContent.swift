import AppKit
import SwiftUI

struct MenuBarContent: View {
    @Environment(DiskStatus.self) private var disk
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("剩余空间 \(disk.availableText)")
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
