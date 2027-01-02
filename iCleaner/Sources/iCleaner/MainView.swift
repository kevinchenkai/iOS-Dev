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
                case .report:
                    ReportView()
                case .growth:
                    GrowthView()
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
        // 直接放进分栏时，内容变高会把整个窗口的内容往上顶
        ScrollView {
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
                SwapStatus()
                    .padding(.top, 20)
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toolbar {
            Button("刷新", systemImage: "arrow.clockwise") { disk.refresh() }
        }
    }
}

/// 交换文件和开机时间。交换文件和主目录共用磁盘空间，只有重启才能明显变小
private struct SwapStatus: View {
    @Environment(DiskStatus.self) private var disk
    @AppStorage(DiskStatus.swapLimitKey) private var limit = DiskStatus.defaultSwapLimit

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("交换文件").foregroundStyle(.secondary)
                    Text(disk.swapBytes?.formattedSize ?? "无法读取").monospacedDigit()
                }
                GridRow {
                    Text("上次开机").foregroundStyle(.secondary)
                    Text(disk.bootDate.map { "\($0.formatted(date: .abbreviated, time: .shortened))（\($0.formatted(.relative(presentation: .numeric)))）" } ?? "无法读取")
                }
                GridRow {
                    Text("提醒重启").foregroundStyle(.secondary)
                    Picker("提醒重启", selection: $limit) {
                        ForEach([2, 4, 8, 16], id: \.self) { Text("交换文件超过 \($0) GB 时").tag($0) }
                        Text("不提醒").tag(0)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if disk.isSwapLarge(limit: limit) {
                Label("交换文件已经超过 \(limit) GB。内存不够用时系统会把内容写到磁盘上，重启电脑可以释放这部分空间。", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
