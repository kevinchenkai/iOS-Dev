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
    }

    public private(set) var disabledRules: Set<String> = []
    public private(set) var minIdleHours: [String: Int] = [:]
    public private(set) var keepLatest: [String: Int] = [:]
    public private(set) var keepPaths: [RelativePath] = []

    public static let standard = RuleConfig()

    private init() {}

    public init(json: Data, rules: [CleanRule] = RuleCatalog.all) throws(Invalid) {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { throw .malformed("不是 JSON 对象") }
        let known: Set = ["version", "disabledRules", "minIdleHours", "keepLatest", "keepPaths"]
        if let extra = object.keys.sorted().first(where: { !known.contains($0) }) { throw .unknownField(extra) }
        guard object["version"] as? Int == 1 else { throw .malformed("version 必须是 1") }

        let byID = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0) })

        disabledRules = Set(try Self.value(object, "disabledRules", default: [String]()))
        if let unknown = disabledRules.sorted().first(where: { byID[$0] == nil }) { throw .unknownRule(unknown) }

        minIdleHours = try Self.value(object, "minIdleHours", default: [:])
        keepLatest = try Self.value(object, "keepLatest", default: [:])
        for (values, minimum) in [(minIdleHours, \CleanRule.minIdleHours), (keepLatest, \CleanRule.keepLatest)] {
            for (id, value) in values.sorted(by: { $0.key < $1.key }) {
                guard let rule = byID[id] else { throw .unknownRule(id) }
                guard value >= rule[keyPath: minimum], value <= 24 * 3650 else { throw .loosens(id) }
                guard rule.tier != .viewOnly, minimum != \.keepLatest || rule.keepLatest > 0 else { throw .notApplicable(id) }
            }
        }

        for path in try Self.value(object, "keepPaths", default: [String]()) {
            guard path.hasPrefix("~/"), let relative = try? RelativePath(String(path.dropFirst(2))) else { throw .badPath(path) }
            keepPaths.append(relative)
        }
    }

    private static func value<T>(_ object: [String: Any], _ key: String, default fallback: T) throws(Invalid) -> T {
        guard let raw = object[key] else { return fallback }
        guard let value = raw as? T else { throw .malformed("\(key) 类型不对") }
        return value
    }

    /// 没有配置文件时用默认值；文件存在但读不了也算无效
    public static func load(from home: HomeDirectory) -> Result<RuleConfig, Invalid> {
        let path = home.path + "/Library/Application Support/iCleaner/config.json"
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return errno == ENOENT ? .success(.standard) : .failure(.unreadable) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let data = try? file.read(upToCount: 64 * 1024 + 1), data.count <= 64 * 1024 else { return .failure(.unreadable) }
        do throws(Invalid) { return .success(try RuleConfig(json: data)) } catch { return .failure(error) }
    }
}
