import AppKit
import SwiftUI

@main
struct ICleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var disk = DiskStatus()
    @State private var scan = ScanModel()
    @State private var clean = CleanModel.shared

    var body: some Scene {
        Window("iCleaner", id: MainView.windowID) {
            MainView()
                .environment(disk)
                .environment(scan)
                .environment(clean)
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

    /// 正在清理时，做完当前这一项再退出
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard CleanModel.shared.isCleaning else { return .terminateNow }
        Task {
            await CleanModel.shared.finishCurrentWork()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
