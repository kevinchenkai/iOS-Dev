import Foundation

/// iCleaner 自己的数据目录 `~/Library/Application Support/iCleaner`：配置、审计日志、空间统计和执行锁。
/// 除了清理本身，只有这里会写文件。
struct AppFolder {
    private static let location = ["Library", "Application Support"]
    private static let logDays = 90.0
    private static let logSizeLimit = 16 * 1024 * 1024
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

    /// 返回 nil 说明有别的批次正在执行
    func lock() throws -> ExclusiveLock? { try folder.lockFile("execution.lock", waits: false) }

    // MARK: 审计日志

    /// 文件名按时间排序，后面加几位随机字符避免重名
    func newLog(at date: Date) throws -> AuditLogFile {
        let name = Self.newName(at: date, suffix: ".jsonl")
        return AuditLogFile(name: name, file: try folder.makeFolder("logs").newFile(name))
    }

    /// 日志文件名和内容，新的在前
    func logs() throws -> [(name: String, read: () throws -> Data)] {
        let logs: DirectoryHandle
        do { logs = try folder.openChild("logs") } catch FileSystemError.notFound { return [] }
        return try logs.entryNames().filter { Self.date(ofLog: $0) != nil }.reversed().map { name in
            (name, { try logs.readFile(name, limit: Self.logSizeLimit) })
        }
    }

    /// 只清确实是自己写的、而且确实过期的：文件名、内容里的时间和文件最近的变动都要超过期限。
    /// 只在 `names` 里挑，这些是 `CleanHistory` 核对过、确认不再需要的
    func discardOldLogs(_ names: Set<String>, now: Date) throws {
        func isOld(_ date: Date) -> Bool { now.timeIntervalSince(date) > Self.logDays * 24 * 3600 }
        let logs = try folder.openChild("logs")
        for name in names {
            guard let date = Self.date(ofLog: name), isOld(date),
                  let node = try? logs.metadata(name), node.kind == .file, isOld(node.latestChange.date),
                  let data = try? logs.readFile(name, limit: Self.logSizeLimit), CleanHistory.isLog(name, data),
                  try logs.metadata(name) == node else { continue }
            try logs.discardFile(name)
        }
    }

    // MARK: 空间统计

    /// 先写临时文件再换上去，不会留下写了一半的
    func saveSnapshot(_ data: Data, at date: Date) throws {
        try folder.makeFolder("snapshots").replaceFile(Self.newName(at: date, suffix: ".json"), with: data)
    }

    /// 新的在前
    func snapshots() throws -> [(name: String, read: () throws -> Data)] {
        let snapshots: DirectoryHandle
        do { snapshots = try folder.openChild("snapshots") } catch FileSystemError.notFound { return [] }
        return try snapshots.entryNames().filter { Self.date(of: $0, suffix: ".json") != nil }.reversed().map { name in
            (name, { try snapshots.readFile(name, limit: Self.logSizeLimit) })
        }
    }

    /// 只清确实是自己写的。读不懂的不算数，也不动
    func discardOldSnapshots(keeping count: Int) throws {
        let names = try snapshots().filter { (try? $0.read()).flatMap(SpaceHistory.decode) != nil }.map(\.name)
        let snapshots = try folder.openChild("snapshots")
        for name in names.dropFirst(count) { try snapshots.discardFile(name) }
    }

    // MARK: 文件名

    /// 时间加几位随机字符，避免重名
    private static func newName(at date: Date, suffix: String) -> String {
        nameFormat.format(date) + "-" + UUID().uuidString.prefix(8).lowercased() + suffix
    }

    private static let nameFormat = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
    )

    static func date(ofLog name: String) -> Date? { date(of: name, suffix: ".jsonl") }

    private static func date(of name: String, suffix: String) -> Date? {
        guard let stem = middle(of: name, prefix: "", suffix: suffix), stem.count == 26 else { return nil }
        let time = String(stem.prefix(17)), tail = stem.dropFirst(17)
        guard tail.first == "-", isHexadecimal(tail.dropFirst()), let date = try? nameFormat.parseStrategy.parse(time), nameFormat.format(date) == time else { return nil }
        return date
    }

    // MARK: 始终保留

    /// 改配置的和正在清理的共用这把锁：保存成功的设置，对之后才动手的每一项都有效。
    /// `waits` 为假时，锁在别人手里就返回 nil
    func lockConfig(waits: Bool) throws -> ExclusiveLock? { try folder.lockFile("config.lock", waits: waits) }

    /// 在配置里增加或去掉保留路径，其他设置原样不动。现有配置无效时不改，以免盖掉用户写的内容。
    func changeKeepPaths(adding added: [RelativePath] = [], removing removed: [RelativePath] = []) throws {
        // 从读到写都拿着锁，同时来的另一次修改等这次写完再读，不会互相盖掉
        guard let lock = try lockConfig(waits: true) else { throw FileSystemError.failed(folder.path, code: EWOULDBLOCK) }
        defer { withExtendedLifetime(lock) {} }
        let before = try configNode()

        var object: [String: Any] = ["version": 1]
        do {
            let data = try folder.readFile("config.json", limit: RuleConfig.sizeLimit)
            _ = try RuleConfig(json: data)
            object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? object
        } catch FileSystemError.notFound {}

        var paths = object["keepPaths"] as? [String] ?? []
        paths.removeAll { removed.map(\.displayPath).contains($0) }
        paths += added.map(\.displayPath).filter { !paths.contains($0) }
        object["keepPaths"] = paths
        let compact: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        var data = try JSONSerialization.data(withJSONObject: object, options: compact.union(.prettyPrinted))
        if data.count > RuleConfig.sizeLimit { data = try JSONSerialization.data(withJSONObject: object, options: compact) }
        guard data.count <= RuleConfig.sizeLimit else { throw RuleConfig.Invalid.tooLarge }
        // 写进去之前先确认自己读得懂，而且保护确实生效
        let result = try RuleConfig(json: data)
        guard added.allSatisfy(result.keepPaths.contains) else { throw RuleConfig.Invalid.malformed("keepPaths") }
        // 手动编辑不会等锁。读过之后文件又变了，就不覆盖
        guard try configNode() == before else { throw FileSystemError.changed(folder.path + "/config.json") }
        try folder.replaceFile("config.json", with: data)
    }

    private func configNode() throws -> FileNode? {
        do { return try folder.metadata("config.json") } catch FileSystemError.notFound { return nil }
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
