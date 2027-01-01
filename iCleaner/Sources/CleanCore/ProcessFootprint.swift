import Foundation

/// 一个进程牵涉到哪些位置。拿不准时偏向“在使用”。
struct ProcessFootprint {
    let process: RunningProcess
    private let directory: [String]
    /// 程序文件和当前目录，已统一写法
    private let places: String
    /// 每个参数的各种等价写法，已统一写法
    private let arguments: String

    init(_ process: RunningProcess) {
        self.process = process
        directory = process.workingDirectory.split(separator: "/").map { normalizedName(String($0)) }
        places = normalizedName(process.path + "\n" + process.workingDirectory)
        arguments = normalizedName(process.arguments.flatMap(Self.spellings).joined(separator: "\n"))
    }

    /// 参数里路径的写法太多（`-I路径`、`--选项=路径`、逗号分隔……），不逐一解析选项，提到就算。
    ///
    /// 相对路径总是先退到某个共同的上级，再往下走到处理对象，所以整理掉多余的分隔符和 `..` 之后，
    /// 一定含有“处理对象去掉与当前目录相同的开头”这一段。进程启动后可能换过目录，所以再按主目录算一遍。
    func touches(_ path: RelativePath, home: HomeDirectory) -> Bool {
        let inHome = path.components.map(normalizedName)
        let full = home.path.split(separator: "/").map { normalizedName(String($0)) } + inHome
        let shared = zip(full, directory).prefix { $0 == $1 }.count
        let fromHome = inHome.joined(separator: "/")
        return Self.mentions(fromHome, in: places)
            || Self.mentions(fromHome, in: arguments)
            || Self.mentions(full.dropFirst(shared).joined(separator: "/"), in: arguments)
    }

    /// 出现了这段路径，而且不是更长名称的一部分
    private static func mentions(_ path: String, in text: String) -> Bool {
        guard !path.isEmpty else { return false }
        var rest = text[...]
        while let range = rest.range(of: path) {
            guard let next = rest[range.upperBound...].first, next.isLetter || next.isNumber || "._-".contains(next) else { return true }
            rest = rest[range.upperBound...]
        }
        return false
    }

    /// 原文，加上去掉转义、按常见分隔符拆开、整理掉 `//` `/./` `名称/../` 之后的写法
    private static func spellings(_ argument: String) -> [String] {
        var texts = [argument]
        if argument.contains("%"), let decoded = argument.removingPercentEncoding { texts.append(decoded) }
        if argument.contains("\\") { texts.append(argument.replacing("\\", with: "")) }
        texts += texts.flatMap { text in
            ([text[...]] + text.split { "=:,;|&()<>\"'".contains($0) || $0.isWhitespace })
                .filter { $0.contains("/.") || $0.contains("//") }
                .flatMap { [tidied($0, droppingParents: false), tidied($0, droppingParents: true)] }
        }
        return texts
    }

    private static func tidied(_ text: Substring, droppingParents: Bool) -> String {
        var parts: [Substring] = []
        for part in text.split(separator: "/") where part != "." {
            if droppingParents, part == "..", let last = parts.last, last != ".." { parts.removeLast() } else { parts.append(part) }
        }
        return (text.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/")
    }
}
