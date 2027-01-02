import Testing
@testable import CleanCore

@Suite struct DiskMapTests {
    private func map(total: Int64 = 1000, free: Int64, swap: Int64? = nil, home: Int64? = nil, cleanable: Int64 = 0) -> DiskMap {
        DiskMap(space: VolumeSpace(totalBytes: total, availableBytes: free), swap: swap, home: home, cleanable: cleanable)
    }

    @Test func cleanableIsTakenOutOfHome() {
        let map = map(free: 200, swap: 50, home: 300, cleanable: 20)
        #expect(map.sizes == [.home: 280, .cleanable: 20, .swap: 50, .other: 450, .free: 200])
    }

    /// 没统计过主目录时，能清理的照样显示，其余算在没有统计的里面
    @Test func cleanableIsShownWithoutASnapshot() {
        let map = map(free: 200, cleanable: 20)
        #expect(map.sizes == [.home: 0, .cleanable: 20, .swap: 0, .other: 780, .free: 200] && !map.hasHome)
    }

    /// 各个数字不是同时读的。对不上时也不能超出整块磁盘，或者出现负数
    @Test func oldNumbersNeverExceedTheDisk() {
        #expect(map(free: 900, swap: 60, home: 500, cleanable: 10).sizes == [.home: 30, .cleanable: 10, .swap: 60, .other: 0, .free: 900])
        #expect(map(free: 2000, swap: -5, home: -5, cleanable: -5).sizes == [.home: 0, .cleanable: 0, .swap: 0, .other: 0, .free: 1000])
    }

    @Test func smallPartsStillGetACell() {
        let cells = map(total: 1_000_000, free: 100_000, swap: 1, home: 200_000, cleanable: 1).cells(250)
        #expect(cells.count == 250)
        #expect(cells.count { $0 == .swap } == 1 && cells.count { $0 == .cleanable } == 1)
        #expect(map(total: 0, free: 0).cells(250).isEmpty)
    }

    /// 随机的数字：格数正好、同一部分连在一起、有内容才有格子，而且和实际比例相差不大
    @Test func cellsMatchTheProportions() {
        for _ in 0..<2000 {
            let total = Int64.random(in: 1...1_000_000)
            let map = map(total: total, free: .random(in: 0...total), swap: .random(in: 0...total / 4), home: .random(in: 0...total), cleanable: .random(in: 0...total / 20))
            let cells = map.cells(250)
            #expect(cells.count == 250 && map.sizes.values.reduce(0, +) == total)
            #expect(zip(cells, cells.dropFirst()).count { $0 != $1 } == Set(cells).count - 1)
            for part in DiskMap.Part.allCases {
                let count = cells.count { $0 == part }, exact = Double(map[part]) / Double(total) * 250
                #expect((count > 0) == (map[part] > 0))
                #expect(abs(Double(count) - exact) < 5)
            }
        }
    }
}
