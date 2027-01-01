import Foundation

/// iCleaner 自己的数据目录 `~/Library/Application Support/iCleaner`：配置、审计日志和执行锁。
/// 除了清理本身，只有这里会写文件。
struct AppFolder {
    private static let location = ["Library", "Application Support"]
    private static let logDays = 90.0
    private let folder: DirectoryHandle

    /// 没有就新建
    init(creatingIn home: HomeDirectory) throws {
        folder = try home.handle.openDescendant(Self.location).makeFolder("iCleaner")
    }

    /// 只读取，不新建
    init(existingIn home: HomeDirectory) throws {
        folder = try home.handle.openDescendant(Self.location + ["iCleaner"])
    }

    // MARK: 执行锁

    func lock() throws -> ExclusiveLock? { try folder.lockFile("execution.lock") }

    // MARK: 审计日志

    /// 文件名按时间排序，后面加几位随机字符避免重名
    func newLog(at date: Date) throws -> AuditLogFile {
        let name = Self.nameFormat.format(date) + "-" + UUID().uuidString.prefix(8).lowercased() + ".jsonl"
        return AuditLogFile(name: name, file: try folder.makeFolder("logs").newFile(name))
    }

    /// 日志文件名和内容，新的在前
    func logs() throws -> [(name: String, read: () throws -> Data)] {
        let logs: DirectoryHandle
        do { logs = try folder.openChild("logs") } catch FileSystemError.notFound { return [] }
        return try logs.entryNames().filter { Self.date(ofLog: $0) != nil }.reversed().map { name in
            (name, { try logs.readFile(name, limit: 16 * 1024 * 1024) })
        }
    }

    /// 只认自己起的文件名，别的一概不动
    func discardOldLogs(now: Date) throws {
        let logs = try folder.makeFolder("logs")
        for name in try logs.entryNames() {
            guard let date = Self.date(ofLog: name), now.timeIntervalSince(date) > Self.logDays * 24 * 3600,
                  try logs.metadata(name).kind == .file else { continue }
            try logs.discardFile(name)
        }
    }

    private static let nameFormat = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
    )

    static func date(ofLog name: String) -> Date? {
        guard let stem = middle(of: name, prefix: "", suffix: ".jsonl"), stem.count == 26 else { return nil }
        let time = String(stem.prefix(17)), tail = stem.dropFirst(17)
        guard tail.first == "-", isHexadecimal(tail.dropFirst()), let date = try? nameFormat.parseStrategy.parse(time), nameFormat.format(date) == time else { return nil }
        return date
    }

    // MARK: 始终保留

    /// 在配置里增加或去掉保留路径，其他设置原样不动。现有配置无效时不改，以免盖掉用户写的内容。
    func changeKeepPaths(adding added: [RelativePath] = [], removing removed: [RelativePath] = []) throws {
        var object: [String: Any] = ["version": 1]
        do {
            let data = try folder.readFile("config.json")
            _ = try RuleConfig(json: data)
            object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? object
        } catch FileSystemError.notFound {}

        var paths = object["keepPaths"] as? [String] ?? []
        paths.removeAll { removed.map(\.displayPath).contains($0) }
        paths += added.map(\.displayPath).filter { !paths.contains($0) }
        object["keepPaths"] = paths
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // 写进去之前先确认自己读得懂，而且保护确实生效
        let result = try RuleConfig(json: data)
        guard added.allSatisfy(result.keepPaths.contains) else { throw RuleConfig.Invalid.malformed("keepPaths") }
        try folder.replaceFile("config.json", with: data)
    }
}

extension RuleConfig {
    /// 始终保留：以后扫描都不再列为可清理
    public static func keep(_ paths: [RelativePath], in home: HomeDirectory) throws {
        try AppFolder(creatingIn: home).changeKeepPaths(adding: paths)
    }

    /// 取消之前设置的保留
    public static func stopKeeping(_ paths: [RelativePath], in home: HomeDirectory) throws {
        try AppFolder(creatingIn: home).changeKeepPaths(removing: paths)
    }
}
