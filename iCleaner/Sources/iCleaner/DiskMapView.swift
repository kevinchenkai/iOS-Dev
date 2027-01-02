import CleanCore
import SwiftUI

/// 磁盘格子图：整块磁盘分成许多格，一格一格看得出谁占了多少。先填满一列再换下一列，各部分连成一片
struct DiskMapView: View {
    let map: DiskMap
    var columns = 50
    var rows = 5
    var gap: CGFloat = 2.5
    /// 鼠标停在哪一部分上，其余的变淡
    @Binding var highlighted: DiskMap.Part?
    @State private var size: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cells = map.cells(columns * rows)
        HStack(spacing: gap) {
            ForEach(0..<columns, id: \.self) { column in
                VStack(spacing: gap) {
                    ForEach(0..<rows, id: \.self) { row in
                        let index = column * rows + row, part = cells.indices.contains(index) ? cells[index] : .free
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(part.color)
                            .opacity(highlighted == nil || highlighted == part ? 1 : 0.25)
                            // 数字有变化时从左到右依次变色，像被擦过去一样
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.35).delay(Double(column) * 0.012), value: part)
                    }
                }
            }
        }
        .aspectRatio(CGFloat(columns) / CGFloat(rows), contentMode: .fit)
        // 菜单栏面板按最小高度排版，不固定会被压没
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onContinuousHover { phase in
            guard case .active(let point) = phase, size.width > 0, size.height > 0 else { return highlighted = nil }
            let column = min(max(Int(point.x / size.width * CGFloat(columns)), 0), columns - 1)
            let index = column * rows + min(max(Int(point.y / size.height * CGFloat(rows)), 0), rows - 1)
            highlighted = cells.indices.contains(index) ? cells[index] : nil
        }
        .accessibilityElement()
        .accessibilityLabel("磁盘格子图")
        .accessibilityValue(map.shownParts.map { "\(map.name(of: $0)) \(map[$0].formattedSize)" }.joined(separator: "，"))
    }
}

/// 格子图的图例，同时写明每一部分的大小
struct DiskMapLegend: View {
    let map: DiskMap
    @Binding var highlighted: DiskMap.Part?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(map.shownParts, id: \.self) { part in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(part.color)
                            .frame(width: 10, height: 10)
                        Text(map.name(of: part))
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    Text(map[part].formattedSize)
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                }
                .opacity(highlighted == nil || highlighted == part ? 1 : 0.45)
                .contentShape(.rect)
                .onHover { highlighted = $0 ? part : nil }
                .help(map.explanation(of: part))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .lineLimit(1)
        .accessibilityHidden(true)
    }
}

extension DiskMap.Part {
    var color: Color {
        switch self {
        case .home: Theme.home
        case .cleanable: Theme.cleanable
        case .swap: Theme.swap
        case .other: Theme.other
        case .free: Theme.empty
        }
    }
}

extension DiskMap {
    /// 有内容的部分
    var shownParts: [Part] { Part.allCases.filter { self[$0] > 0 } }

    func name(of part: Part) -> String {
        switch part {
        case .home: "主目录"
        case .cleanable: "能清理"
        case .swap: "交换文件"
        case .other: hasHome ? "没有统计" : "其他已用"
        case .free: "可用"
        }
    }

    func explanation(of part: Part) -> String {
        switch part {
        case .home: "主目录里统计到的，明细在“大目录”"
        case .cleanable: "上次扫描到的，包括要由你决定的"
        case .swap: "内存不够用时系统写到磁盘上的，重启可以释放"
        case .other: hasHome ? "系统、应用，以及 Work、桌面、文稿等 iCleaner 不进去看的位置" : "在“大目录”统计一次，就能分出主目录占多少"
        case .free: "现在的剩余空间"
        }
    }
}

extension DiskStatus {
    /// 把现在的空间、最近一次统计和这次扫描合在一起
    func map(home: Int64?, report: ScanReport?) -> DiskMap? {
        space.map { DiskMap(space: $0, swap: swapBytes, home: home, cleanable: report?.cleanableBytes ?? 0) }
    }
}

extension ScanReport {
    /// 能清理的合计，包括要由用户决定的
    var cleanableBytes: Int64 { CleanTier.allCases.filter { $0 != .viewOnly }.reduce(0) { $0 + reclaimableBytes(in: $1) } }
}
