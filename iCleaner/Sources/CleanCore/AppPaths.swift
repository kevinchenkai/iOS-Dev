import Foundation

/// App 自己的数据目录。只计算路径，不创建任何目录。
/// 根目录由调用方传入，测试可以指向临时目录。
public struct AppPaths: Sendable, Equatable {
    public let dataDirectory: URL

    public init(applicationSupport: URL) {
        dataDirectory = applicationSupport.appending(path: "iCleaner", directoryHint: .isDirectory)
    }

    /// 审计日志目录：~/Library/Application Support/iCleaner/logs/
    public var logsDirectory: URL {
        dataDirectory.appending(path: "logs", directoryHint: .isDirectory)
    }

    public static var standard: AppPaths {
        AppPaths(applicationSupport: .applicationSupportDirectory)
    }
}
