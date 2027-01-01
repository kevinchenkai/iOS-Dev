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
        let name = normalizedName(name)
        return switch form {
        case .exact: name == text
        case .prefix: name.hasPrefix(text)
        case .suffix: name.hasSuffix(text)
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
            pattern = path.split(separator: "/").map { NamePattern(String($0)) }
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
        if path.components.contains(where: isForbiddenName) { return BlockReason(.forbiddenPath, ".git") }
        if let hit = Self.forbidden.first(where: { $0.overlaps(path) }) { return BlockReason(.forbiddenPath, hit.label) }
        if let hit = Self.kept.first(where: { $0.overlaps(path) }) { return BlockReason(.keptApp, hit.label) }
        if let hit = userKept.first(where: { $0.overlaps(path) }) { return BlockReason(.userKept, hit.label) }
        return nil
    }

    /// 连元数据都不能读的位置：禁区本身和里面的一切。追踪链接、遍历目录时，每往下一级都要先问它。
    /// - Parameters:
    ///   - components: 相对主目录；在主目录之外为空
    ///   - name: 准备访问的这一级的名称
    static func isOffLimits(_ components: [String], name: String) -> Bool {
        normalizedName(name) == forbiddenName || forbidden.contains { $0.contains(components) }
    }

    /// 在任何位置都不能碰的名称
    public func isForbiddenName(_ name: String) -> Bool {
        normalizedName(name) == Self.forbiddenName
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
