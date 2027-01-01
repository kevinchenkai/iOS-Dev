import CleanCore
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview, clean, report, growth, history

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "概览"
        case .clean: "清理"
        case .report: "大目录"
        case .growth: "空间增长"
        case .history: "清理记录"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.needle"
        case .clean: "sparkles"
        case .report: "folder"
        case .growth: "chart.line.uptrend.xyaxis"
        case .history: "clock.arrow.circlepath"
        }
    }

    var placeholder: String {
        switch self {
        case .overview, .clean, .history: ""
        case .report: "只列出大小和删除代价，不提供删除。M4 完成。"
        case .growth: "对比两次扫描，指出哪个目录变大了。M4 完成。"
        }
    }
}

struct MainView: View {
    static let windowID = "main"

    @State private var selection: SidebarSection = .overview

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: $selection) { section in
                Label(section.title, systemImage: section.symbol)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            Group {
                switch selection {
                case .overview:
                    OverviewView()
                case .clean:
                    CleanView()
                case .history:
                    HistoryView()
                case .report, .growth:
                    ContentUnavailableView(
                        selection.title,
                        systemImage: selection.symbol,
                        description: Text(selection.placeholder)
                    )
                }
            }
            .navigationTitle(selection.title)
        }
        .frame(minWidth: 680, minHeight: 420)
    }
}

struct OverviewView: View {
    @Environment(DiskStatus.self) private var disk

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("剩余空间")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(disk.availableText)
                .font(.system(size: 44, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if let space = disk.space {
                ProgressView(value: space.usedFraction)
                Text("共 \(space.totalBytes.formattedSize)，已用 \(space.usedFraction.formatted(.percent.precision(.fractionLength(0))))")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .toolbar {
            Button("刷新", systemImage: "arrow.clockwise") { disk.refresh() }
        }
    }
}
