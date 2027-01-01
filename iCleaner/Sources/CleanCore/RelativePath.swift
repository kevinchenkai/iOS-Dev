import Foundation

public enum PathError: Error, Equatable {
    case invalidComponent(String)
    case empty
}

/// 相对主目录的路径，以分量保存。创建时就拒绝 `..`、`/`、空分量等写法，
/// 后续代码不需要再处理路径注入。
public struct RelativePath: Hashable, Sendable, CustomStringConvertible {
    public let components: [String]

    public init(_ components: [String]) throws {
        guard !components.isEmpty else { throw PathError.empty }
        for component in components where !Self.isValid(component) {
            throw PathError.invalidComponent(component)
        }
        self.components = components
    }

    public init(_ string: String) throws {
        try self.init(string.split(separator: "/", omittingEmptySubsequences: false).map(String.init))
    }

    public func appending(_ name: String) throws -> RelativePath {
        try RelativePath(components + [name])
    }

    public var description: String { components.joined(separator: "/") }

    /// 界面和 JSON 里显示的写法，不含用户名
    public var displayPath: String { "~/" + description }

    static func isValid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}

/// 文件名比较用的统一写法。本机磁盘不区分大小写，同一个名字也可能有两种 Unicode 写法；
/// 零宽字符等看不见的字符一并去掉，避免伪装成别的名字。
public func normalizedName(_ name: String) -> String {
    let visible = String(String.UnicodeScalarView(name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }))
    return visible
        .folding(options: .caseInsensitive, locale: nil)
        .precomposedStringWithCanonicalMapping
}
