import Foundation

/// 某个位置所在卷的空间情况。只读。
public struct VolumeSpace: Sendable, Equatable {
    public let totalBytes: Int64
    /// 实际剩余空间，与 `df` 口径一致，不含系统“可清除”空间。
    public let availableBytes: Int64

    public init(totalBytes: Int64, availableBytes: Int64) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(1 - Double(availableBytes) / Double(totalBytes), 0), 1)
    }

    public enum ReadError: Error {
        case missingValues
    }

    public static func read(at url: URL) throws -> VolumeSpace {
        // URL 会缓存资源值，先清掉，避免一直显示旧数字
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        guard let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity else {
            throw ReadError.missingValues
        }
        return VolumeSpace(totalBytes: Int64(total), availableBytes: Int64(available))
    }
}
