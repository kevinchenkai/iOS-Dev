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
                    OverviewView(selection: $selection)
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
        .frame(minWidth: 760, minHeight: 480)
    }
}
