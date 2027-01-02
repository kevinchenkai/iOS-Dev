import Foundation

/// 单个文件名的匹配模式，只支持开头或结尾的 `*`
struct NamePattern: Sendable {
    private enum Form { case exact, prefix, suffix, contains }
    private let form: Form
    private let text: String

    init(_ pattern: String) {
        let leading = pattern.hasPrefix("*"), trailing = pattern.hasSuffix("*")
        form = switch (leading, trailing) {
        case (false, false): .exact
        case (false, true): .prefix
        case (true, false): .suffix
        case (true, true): .contains
        }
        text = normalizedName(pattern.trimmingCharacters(in: CharacterSet(charactersIn: "*")))
    }

    func matches(_ name: String) -> Bool {
        // 这是拦截判断，按字节比较：后面紧跟组合符的名称也算对得上
        let name = normalizedName(name).utf8, text = text.utf8
        return switch form {
        case .exact: name.elementsEqual(text)
        case .prefix: name.starts(with: text)
        case .suffix: name.suffix(text.count).elementsEqual(text)
        case .contains: name.contains(text)
        }
    }
}

/// 禁区与保留名单。判断顺序固定为 禁区 → 保留名单 → 用户保留路径，都先于任何规则。
public struct PathPolicy: Sendable {
    fileprivate struct Entry: Sendable {
        let pattern: [NamePattern]
        let label: String

        init(_ path: String, label: String) {
            pattern = pathComponents(path).map { NamePattern($0) }
            self.label = label
        }

        /// 在条目之内，或者是条目的上级（处理上级会连带影响它）
        func overlaps(_ path: RelativePath) -> Bool {
            zip(pattern, path.components).allSatisfy { $0.matches($1) }
        }

        func contains(_ components: [String]) -> Bool {
            components.count >= pattern.count && zip(pattern, components).allSatisfy { $0.matches($1) }
        }
    }

    private static let forbidden: [Entry] = [
        "Work", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", ".Trash",
        ".ssh", ".gnupg", ".aws", ".kube",
        "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage", "Library/Photos",
        "Library/Messages", "Library/Mail", "Library/Cookies", "Library/Preferences",
        "Library/Containers", "Library/Group Containers",
        "Library/Application Support/MobileSync", "Library/Application Support/iCleaner",
    ].map { Entry($0, label: "~/" + $0) }

    private static let kept: [Entry] = [
        ("微信", ["Caches", "Application Support", "Containers", "Group Containers"].flatMap {
            ["Library/\($0)/com.tencent.xinWeChat*", "Library/\($0)/*.com.tencent.xinWeChat*"]
        }),
        ("Edge", ["Library/Caches/Microsoft Edge", "Library/Caches/com.microsoft.edgemac*", "Library/Caches/com.microsoft.EdgeUpdater",
                  "Library/Application Support/Microsoft Edge", "Library/Application Support/Microsoft/EdgeUpdater"]),
        ("Chrome", ["Library/Caches/Google/Chrome", "Library/Caches/com.google.Chrome*", "Library/Application Support/Google/Chrome"]),
        ("Codex", ["Library/Caches/Codex", "Library/Caches/com.openai.codex*", "Library/Application Support/Codex",
                   "Library/Application Support/com.openai.codex", ".codex", ".cache/codex-runtimes"]),
        ("antigravity", ["Library/Caches/com.google.antigravity*", "Library/Application Support/Antigravity", ".antigravity*", ".gemini"]),
    ].flatMap { app, paths in paths.map { Entry($0, label: app) } }

    private static let forbiddenName = normalizedName(".git")

    private let userKept: [Entry]

    public init(userKept: [RelativePath] = []) {
        self.userKept = userKept.map { Entry(literal: $0) }
    }

    /// 返回拒绝原因；nil 表示禁区和保留名单都不涉及
    public func denial(for path: RelativePath) -> BlockReason? {
        if path.components.contains(where: Self.isForbiddenName) { return BlockReason(.forbiddenPath, ".git") }
        if let hit = Self.forbidden.first(where: { $0.overlaps(path) }) { return BlockReason(.forbiddenPath, hit.label) }
        if let hit = Self.kept.first(where: { $0.overlaps(path) }) { return BlockReason(.keptApp, hit.label) }
        if let hit = userKept.first(where: { $0.overlaps(path) }) { return BlockReason(.userKept, hit.label) }
        return nil
    }

    /// 这个位置属于哪个要保留的应用。它的上级目录不算
    static func keptApp(containing path: RelativePath) -> String? { kept.first { $0.contains(path.components) }?.label }

    // MARK: - 访问前的检查

    /// 主目录之外只有这几处可以读元数据，用来弄清启动入口指向哪里：系统、应用和 Homebrew 装程序的地方。
    /// 其他位置（外置磁盘、别的用户、临时目录）一律不碰。这是放行判断，要求写法完全一致。
    private static let readableOutsideHome = [
        ["Applications"], ["Library"], ["System", "Library"], ["bin"], ["sbin"], ["usr"], ["opt", "homebrew"],
    ]

    /// 主目录里连元数据都不能读的位置：禁区本身和里面的一切
    static func isOffLimits(inHome components: [String]) -> Bool {
        components.contains(where: isForbiddenName) || forbidden.contains { $0.contains(components) }
    }

    /// 主目录之外的绝对路径能不能读元数据。通往允许位置和主目录的各级上级目录也可以。
    static func isReadable(outsideHome components: [String], home: HomeDirectory) -> Bool {
        let allowed = readableOutsideHome + [pathComponents(home.path)]
        return !components.contains(where: isForbiddenName)
            && (readableOutsideHome.contains { components.starts(with: $0) } || allowed.contains { $0.starts(with: components) })
    }

    /// 在任何位置都不能碰的名称，连元数据也不读
    static func isForbiddenName(_ name: String) -> Bool {
        // 遍历时每个文件都要问一次，先处理最常见的情况
        if name.utf8.count != 4, name.utf8.allSatisfy({ $0 < 128 }) { return false }
        return normalizedName(name) == forbiddenName
    }
}

extension PathPolicy.Entry {
    /// 用户填的路径按字面匹配，里面的 `*` 不当通配符
    fileprivate init(literal path: RelativePath) {
        pattern = path.components.map { NamePattern(literal: $0) }
        label = path.displayPath
    }
}

extension NamePattern {
    fileprivate init(literal name: String) {
        form = .exact
        text = normalizedName(name)
    }
}
