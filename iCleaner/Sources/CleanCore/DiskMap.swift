import Foundation

/// 把整块磁盘分成几部分，再换算成格子，供界面画“磁盘格子图”。各部分加起来正好是整块磁盘
public struct DiskMap: Sendable, Equatable {
    /// 按画图的先后排列
    public enum Part: CaseIterable, Sendable {
        /// 主目录里统计到的，不含能清理的
        case home
        case cleanable, swap
        /// 已经用掉、但没有统计的：系统、禁区等
        case other
        case free
    }

    public let total: Int64
    public let sizes: [Part: Int64]
    /// 有没有统计过主目录。没有时它算在 `other` 里
    public let hasHome: Bool

    /// 几个数字不是同一时刻读的，可能对不上。以现在的剩余空间为准，超出的部分截掉
    public init(space: VolumeSpace, swap: Int64?, home: Int64?, cleanable: Int64) {
        total = max(space.totalBytes, 0)
        hasHome = home != nil
        let free = min(max(space.availableBytes, 0), total)
        var rest = total - free
        func take(_ bytes: Int64) -> Int64 {
            let taken = min(max(bytes, 0), rest)
            rest -= taken
            return taken
        }
        let swap = take(swap ?? 0), cleanable = take(cleanable)
        let home = take((home ?? 0) - cleanable)
        sizes = [.home: home, .cleanable: cleanable, .swap: swap, .other: rest, .free: free]
    }

    public subscript(part: Part) -> Int64 { sizes[part] ?? 0 }

    /// 一共 `count` 格，每格属于哪一部分。再小的部分也至少占一格，多出来的从最大的部分里扣
    public func cells(_ count: Int) -> [Part] {
        guard total > 0, count >= Part.allCases.count else { return [] }
        let exact = Part.allCases.map { (part: $0, share: Double(self[$0]) / Double(total) * Double(count)) }
        var cells = Dictionary(uniqueKeysWithValues: exact.map { ($0.part, $0.share > 0 ? max(Int($0.share), 1) : 0) })
        // 还差几格，先给零头最大的
        let byRemainder = exact.filter { $0.share > 1 }.sorted { $0.share.truncatingRemainder(dividingBy: 1) > $1.share.truncatingRemainder(dividingBy: 1) }
        for (part, _) in byRemainder where cells.values.reduce(0, +) < count { cells[part]! += 1 }
        let largest = exact.max { $0.share < $1.share }!.part
        cells[largest]! += count - cells.values.reduce(0, +)
        return Part.allCases.flatMap { Array(repeating: $0, count: cells[$0]!) }
    }
}
