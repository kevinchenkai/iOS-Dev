import AppKit
import SwiftUI

@main
struct ICleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var disk = DiskStatus()
    @State private var scan = ScanModel()
    @State private var clean = CleanModel.shared
    @State private var history = HistoryModel.shared
    @State private var space = SpaceModel()

    var body: some Scene {
        Window("iCleaner", id: MainView.windowID) {
            MainView()
                .environment(disk)
                .environment(scan)
                .environment(clean)
                .environment(history)
                .environment(space)
        }
        .defaultSize(width: 960, height: 640)

        MenuBarExtra {
            MenuBarContent()
                .environment(disk)
                .environment(scan)
                .environment(space)
        } label: {
            HStack {
                Image(systemName: "internaldrive")
                Text(disk.availableText)
            }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 关掉主窗口后继续留在菜单栏
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 正在清理或放回时，做完当前这一项再退出
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard CleanModel.shared.isCleaning || HistoryModel.shared.isRestoring else { return .terminateNow }
        Task {
            await CleanModel.shared.finishCurrentWork()
            await HistoryModel.shared.finishCurrentWork()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
