import AppKit
import SwiftUI

@main
struct ICleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var disk = DiskStatus()
    @State private var scan = ScanModel()

    var body: some Scene {
        Window("iCleaner", id: MainView.windowID) {
            MainView()
                .environment(disk)
                .environment(scan)
        }
        .defaultSize(width: 860, height: 560)

        MenuBarExtra {
            MenuBarContent()
                .environment(disk)
        } label: {
            HStack {
                Image(systemName: "internaldrive")
                Text(disk.availableText)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 关掉主窗口后继续留在菜单栏
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
