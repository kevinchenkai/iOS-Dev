import AppKit
import CleanCore
import SwiftUI

/// 全 App 共用的颜色：同一样东西在哪一页都是同一个颜色。深浅色各选一套，
/// 相邻的颜色在红绿色弱下也分得清。浅色下绿和橙与背景对比偏低，旁边一定要有文字
enum Theme {
    static let home = Color(light: 0x257de0, dark: 0x338ced)
    static let cleanable = Color(light: 0x00b894, dark: 0x00a888)
    static let swap = Color(light: 0xf47230, dark: 0xe76624)
    static let other = Color(light: 0x8b9099, dark: 0x70747c)
    static let empty = Color.primary.opacity(0.09)
}

private extension Color {
    init(light: Int, dark: Int) {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255, alpha: 1)
        }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light) })
    }
}

extension CleanTier {
    /// 直接删除和进废纸篓用不同的图标和颜色，一眼能分清
    var symbol: (name: String, color: Color) {
        switch self {
        case .rebuildable: ("xmark.bin.fill", .red)
        case .leftovers: ("trash.fill", Theme.cleanable)
        case .yourCall: ("questionmark.circle.fill", Theme.home)
        case .viewOnly: ("eye", .secondary)
        }
    }

    var outcome: String {
        switch self {
        case .rebuildable: "直接删除"
        case .leftovers: "移入废纸篓"
        case .yourCall: "由你决定"
        case .viewOnly: "只显示"
        }
    }
}

extension Int64 {
    var formattedSize: String { formatted(.byteCount(style: .file)) }
    var formattedChange: String { (self > 0 ? "+" : self < 0 ? "−" : "") + Swift.abs(self).formattedSize }
}

extension Date {
    /// “下午3:25”“明天 上午2:30”。不足一分钟的往上算，到了写的时间就一定可以
    var formattedMoment: String {
        let calendar = Calendar.current
        let minute = Date(timeIntervalSinceReferenceDate: (timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
        let time = minute.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(minute) { return time }
        if calendar.isDateInTomorrow(minute) { return "明天 " + time }
        return minute.formatted(date: .abbreviated, time: .shortened)
    }
}

enum Finder {
    @MainActor static func reveal(_ path: RelativePath) {
        NSWorkspace.shared.activateFileViewerSelecting([path.components.reduce(URL.homeDirectory) { $0.appending(path: $1) }])
    }
}

/// 一行里的占比条，数字写在旁边，所以不带文字
struct ShareBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        Capsule()
            .fill(Theme.empty)
            .overlay(alignment: .leading) {
                GeometryReader { Capsule().fill(color).frame(width: max($0.size.width * min(max(fraction, 0), 1), 4)) }
            }
            .frame(width: 84, height: 4)
            .accessibilityHidden(true)
    }
}

/// 还没有内容的页面：说明这里会有什么，以及怎么开始
struct EmptyState<Actions: View>: View {
    /// 插图在 App 包里的名称；没有就用图标
    let illustration: String
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            if let image = Bundle.main.image(forResource: illustration) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 190)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 8)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.title2.weight(.semibold))
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            actions
                .controlSize(.large)
                .padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
