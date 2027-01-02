import CleanCore
import SwiftUI

/// 打开 App 先看到的一页：磁盘用在哪、现在能做什么
struct OverviewView: View {
    @Binding var selection: SidebarSection
    @Environment(DiskStatus.self) private var disk
    @Environment(ScanModel.self) private var scan
    @Environment(SpaceModel.self) private var space
    @State private var highlighted: DiskMap.Part?

    var body: some View {
        // 直接放进分栏时，内容变高会把整个窗口的内容往上顶
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(disk.availableText)
                        .font(.system(size: 46, weight: .semibold))
                    Text("可用")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let space = disk.space {
                        Text("共 \(space.totalBytes.formattedSize)，已用 \(space.usedFraction.formatted(.percent.precision(.fractionLength(0))))")
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                if let map = disk.map(home: space.latest?.homeBytes, report: scan.report) {
                    DiskMapView(map: map, highlighted: $highlighted)
                        .padding(.top, 14)
                    DiskMapLegend(map: map, highlighted: $highlighted)
                        .padding(.top, 14)
                }
                VStack(spacing: 0) {
                    Divider()
                    CleanStatus(selection: $selection)
                    Divider()
                    GrowthStatus(selection: $selection)
                    Divider()
                    SwapStatus()
                }
                .padding(.top, 26)
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .task { await space.load() }
        .toolbar {
            Button("刷新", systemImage: "arrow.clockwise") { disk.refresh() }
                .keyboardShortcut("r")
                .help("重新读取剩余空间（⌘R）")
        }
    }
}

/// 一件可以做的事：现在怎么样，下一步点哪里
private struct StatusRow<Trailing: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String
    /// `detail` 里有路径，只占一行，中间省略
    var isPath = false
    /// 正在进行时的进度，0 到 1；没有总量时用负数
    var progress: Double?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .monospacedDigit()
                if let progress {
                    Group { if progress < 0 { ProgressView() } else { ProgressView(value: progress) } }
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 320)
                }
                Text(detail)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(isPath ? 1 : 2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 16)
            trailing
        }
        .padding(.vertical, 14)
    }
}

private struct CleanStatus: View {
    @Binding var selection: SidebarSection
    @Environment(ScanModel.self) private var scan

    var body: some View {
        switch scan.phase {
        case .idle:
            row("还没有扫描", "看看缓存和旧版本里有多少能清理。扫描只读取大小，不改动任何内容。") {
                Button("开始扫描") { scan.start() }.buttonStyle(.borderedProminent)
            }
        case .scanning(let title):
            row("正在扫描", title.isEmpty ? " " : title, progress: scan.progress) { Button("停止") { scan.cancel() } }
        case .failed(let message):
            row("扫描失败", message) { Button("重新扫描") { scan.start() } }
        case .finished(let report):
            row(
                report.cleanableBytes > 0 ? "能清理 \(report.cleanableBytes.formattedSize)" : "没有可清理的",
                CleanTier.allCases.filter { $0 != .viewOnly && report.reclaimableBytes(in: $0) > 0 }
                    .map { "\($0.outcome) \(report.reclaimableBytes(in: $0).formattedSize)" }.joined(separator: "，")
            ) {
                Button("查看并清理") { selection = .clean }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func row(_ title: String, _ detail: String, progress: Double? = nil, @ViewBuilder trailing: () -> some View) -> some View {
        StatusRow(symbol: SidebarSection.clean.symbol, color: Theme.cleanable, title: title, detail: detail, progress: progress, trailing: trailing)
    }
}

private struct GrowthStatus: View {
    @Binding var selection: SidebarSection
    @Environment(SpaceModel.self) private var space

    var body: some View {
        if let progress = space.progress {
            row("正在统计主目录", progress.isEmpty ? " " : "~/" + progress, progress: -1) { Button("停止") { space.cancel() } }
        } else if let growth = space.growth, let old = space.compared, let latest = space.latest {
            row("\(Self.day(old.takenAt))到\(Self.day(latest.takenAt))，\(Self.describe(growth.usedChange ?? growth.homeChange))", top(growth)) {
                Button("查看明细") { selection = .growth }
            }
        } else if let latest = space.latest {
            row("\(Self.day(latest.takenAt))统计过一次", "主目录 \(latest.homeBytes.formattedSize)。隔几天再统计一次，就能看出哪个目录变大了。") {
                Button("查看大目录") { selection = .report }
            }
        } else {
            row("还没有统计过主目录", "统计一次就能看到大目录，以后还能看出是谁变大了。大约要半分钟。") {
                Button("开始统计") { space.start() }.disabled(space.history == nil)
            }
        }
    }

    private static func day(_ date: Date) -> String { date.formatted(.dateTime.month().day()) }

    private static func describe(_ bytes: Int64) -> String {
        bytes == 0 ? "占用没有变化" : (bytes > 0 ? "多用了 " : "少用了 ") + abs(bytes).formattedSize
    }

    private func top(_ growth: SpaceGrowth) -> String {
        guard let top = growth.changes.first, top.bytes > 0 else { return "没有哪个目录明显变大" }
        return "最多的 \(top.bytes.formattedChange)：\(top.path?.displayPath ?? "主目录里的零散文件")"
    }

    private func row(_ title: String, _ detail: String, progress: Double? = nil, @ViewBuilder trailing: () -> some View) -> some View {
        StatusRow(symbol: SidebarSection.growth.symbol, color: Theme.home, title: title, detail: detail, isPath: space.isScanning || space.growth != nil, progress: progress, trailing: trailing)
    }
}

/// 交换文件和开机时间。交换文件和主目录共用磁盘空间，只有重启才能明显变小
private struct SwapStatus: View {
    @Environment(DiskStatus.self) private var disk
    @AppStorage(DiskStatus.swapLimitKey) private var limit = DiskStatus.defaultSwapLimit

    var body: some View {
        let isLarge = disk.isSwapLarge(limit: limit)
        StatusRow(
            symbol: isLarge ? "exclamationmark.triangle.fill" : "memorychip", color: isLarge ? Theme.swap : .secondary,
            title: "交换文件 \(disk.swapBytes?.formattedSize ?? "无法读取")" + (isLarge ? "，建议重启电脑" : ""),
            detail: (disk.bootDate.map { "上次开机：\($0.formatted(.relative(presentation: .numeric)))。" } ?? "") + "重启可以释放这部分空间。"
        ) {
            Picker("提醒重启", selection: $limit) {
                ForEach([2, 4, 8, 16], id: \.self) { Text("超过 \($0) GB 时提醒").tag($0) }
                Text("不提醒").tag(0)
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}
