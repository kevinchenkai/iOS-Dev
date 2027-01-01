import Foundation

/// 用户配置 `~/Library/Application Support/iCleaner/config.json`。
/// 只能让清理更保守；有任何看不懂或放宽的内容，整份配置视为无效。
public struct RuleConfig: Sendable, Equatable {
    public enum Invalid: Error, Equatable {
        case unreadable
        case malformed(String)
        case unknownField(String)
        case unknownRule(String)
        case loosens(String)
        /// 对这条规则不起作用的设置。不能默默忽略，否则会以为保护已生效。
        case notApplicable(String)
        case badPath(String)
        /// 再写就超过能读的大小了
        case tooLarge
    }

    /// 读和写用同一个上限，免得写进去之后自己读不了
    static let sizeLimit = 64 * 1024

    public private(set) var disabledRules: Set<String> = []
    public private(set) var minIdleHours: [String: Int] = [:]
    public private(set) var keepLatest: [String: Int] = [:]
    public private(set) var keepPaths: [RelativePath] = []

    public static let standard = RuleConfig()

    private init() {}

    public init(json: Data, rules: [CleanRule] = RuleCatalog.all) throws(Invalid) {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { throw .malformed("不是 JSON 对象") }
        guard Self.keyCount(in: json) == Self.keyCount(of: object) else { throw .malformed("有重复的字段") }
        let known: Set = ["version", "disabledRules", "minIdleHours", "keepLatest", "keepPaths"]
        if let extra = object.keys.sorted().first(where: { !known.contains($0) }) { throw .unknownField(extra) }
        guard Self.integer(object["version"]) == 1 else { throw .malformed("version 必须是 1") }

        let byID = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0) })

        disabledRules = Set(try Self.value(object, "disabledRules", default: [String]()))
        if let unknown = disabledRules.sorted().first(where: { byID[$0] == nil }) { throw .unknownRule(unknown) }

        minIdleHours = try Self.numbers(object, "minIdleHours")
        keepLatest = try Self.numbers(object, "keepLatest")
        for (values, minimum) in [(minIdleHours, \CleanRule.minIdleHours), (keepLatest, \CleanRule.keepLatest)] {
            for (id, value) in values.sorted(by: { $0.key < $1.key }) {
                guard let rule = byID[id] else { throw .unknownRule(id) }
                guard value >= rule[keyPath: minimum], value <= 24 * 3650 else { throw .loosens(id) }
                guard rule.tier != .viewOnly, minimum != \.keepLatest || rule.keepLatest > 0 else { throw .notApplicable(id) }
            }
        }

        for path in try Self.value(object, "keepPaths", default: [String]()) {
            guard let relative = RelativePath(displayPath: path) else { throw .badPath(path) }
            keepPaths.append(relative)
        }
    }

    private static func value<T>(_ object: [String: Any], _ key: String, default fallback: T) throws(Invalid) -> T {
        guard let raw = object[key] else { return fallback }
        guard let value = raw as? T else { throw .malformed("\(key) 类型不对") }
        return value
    }

    private static func numbers(_ object: [String: Any], _ key: String) throws(Invalid) -> [String: Int] {
        var numbers: [String: Int] = [:]
        for (id, raw) in try value(object, key, default: [String: Any]()) {
            guard let number = integer(raw) else { throw .malformed("\(key) 类型不对") }
            numbers[id] = number
        }
        return numbers
    }

    /// `true` 会被系统当成 1，这里排除
    private static func integer(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return raw as? Int
    }

    /// 解析后的字典里有多少个键
    private static func keyCount(of value: Any) -> Int {
        if let object = value as? [String: Any] { return object.values.reduce(object.count) { $0 + keyCount(of: $1) } }
        if let array = value as? [Any] { return array.reduce(0) { $0 + keyCount(of: $1) } }
        return 0
    }

    /// 原文里有多少个键：后面跟着冒号的字符串。系统解析时会悄悄丢掉重复的键，
    /// 两边数量不同就说明有重复，丢掉的可能正是要保留的内容。
    private static func keyCount(in json: Data) -> Int {
        let bytes = Array(json)
        var count = 0, index = 0
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "\"") else { index += 1; continue }
            index += 1
            while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1 }
            index += 1
            while index < bytes.count, " \t\r\n".utf8.contains(bytes[index]) { index += 1 }
            if index < bytes.count, bytes[index] == UInt8(ascii: ":") { count += 1 }
        }
        return count
    }

    /// 没有配置文件时用默认值；文件存在但读不了也算无效
    public static func load(from home: HomeDirectory) -> Result<RuleConfig, Invalid> {
        let data: Data
        do {
            data = try home.handle.openDescendant(["Library", "Application Support", "iCleaner"]).readFile("config.json", limit: sizeLimit)
        } catch FileSystemError.notFound {
            return .success(.standard)
        } catch {
            return .failure(.unreadable)
        }
        do throws(Invalid) { return .success(try RuleConfig(json: data)) } catch { return .failure(error) }
    }
}
