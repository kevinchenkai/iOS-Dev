import Darwin
import Foundation

/// 交换文件和开机时间。只读。
public enum SystemStatus {
    /// 交换文件一共占多少磁盘。它和主目录不在一个卷上，但共用空间
    public static func swapBytes() -> Int64? {
        var usage = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0, size == MemoryLayout<xsw_usage>.size else { return nil }
        return Int64(usage.xsu_total)
    }

    public static func bootDate() -> Date? {
        var time = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(time.tv_sec))
    }
}
