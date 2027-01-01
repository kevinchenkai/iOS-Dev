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
        try self.init(pathComponents(string, omittingEmpty: false))
    }

    /// 界面、配置和日志里的写法，必须以 `~/` 开头
    init?(displayPath: String) {
        guard displayPath.utf8.starts(with: "~/".utf8) else { return nil }
        try? self.init(String(displayPath.unicodeScalars.dropFirst(2)))
    }

    public func appending(_ name: String) throws -> RelativePath {
        try RelativePath(components + [name])
    }

    public var description: String { components.joined(separator: "/") }

    /// 界面和 JSON 里显示的写法，不含用户名
    public var displayPath: String { "~/" + description }

    static func isValid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains { $0 == UInt8(ascii: "/") || $0 == 0 }
    }
}

/// 拆开路径。代码里处理路径只能用这两个函数，不能直接用 `split(separator: "/")` 或 `hasPrefix("/")`：
/// Swift 按显示出来的字符拆分，斜杠后面紧跟组合符（例如 U+0301）时会并成一个字符，于是漏掉一级；
/// 系统只认斜杠这个字节。`test.sh` 会检查。
func pathComponents(_ path: some StringProtocol, omittingEmpty: Bool = true) -> [String] {
    String(path).unicodeScalars.split(separator: "/", omittingEmptySubsequences: omittingEmpty).map { String($0) }
}

func isAbsolutePath(_ path: some StringProtocol) -> Bool { path.utf8.first == UInt8(ascii: "/") }

func isHidden(_ name: String) -> Bool { name.utf8.first == UInt8(ascii: ".") }

/// 按格式放行时，去掉名称固定的开头和结尾，返回中间部分；对不上就是 nil。只认 ASCII 名称。
/// 不要自己判断开头再 `dropFirst`：那是按显示出来的字符去掉，会把紧跟着的组合符一起吞掉，剩下的部分反而像是对的。
func middle(of name: String, prefix: String, suffix: String = "") -> String? {
    let bytes = name.utf8
    guard bytes.allSatisfy({ $0 < 128 }), bytes.count >= prefix.utf8.count + suffix.utf8.count,
          bytes.starts(with: prefix.utf8), bytes.suffix(suffix.utf8.count).elementsEqual(suffix.utf8) else { return nil }
    return String(Substring(bytes.dropFirst(prefix.utf8.count).dropLast(suffix.utf8.count)))
}

/// 文件名比较用的统一写法。本机磁盘不区分大小写，同一个名字也可能有两种 Unicode 写法；
/// 零宽字符等看不见的字符一并去掉，避免伪装成别的名字。附加符号一律拆开，这样可以按字节找开头和结尾。
public func normalizedName(_ name: String) -> String {
    let visible = String(String.UnicodeScalarView(name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }))
    return visible
        .folding(options: .caseInsensitive, locale: nil)
        .decomposedStringWithCanonicalMapping
}
