import Darwin
import Foundation

/// 一个进程牵涉到哪些位置。拿不准时偏向“在使用”。
struct ProcessFootprint {
    let process: RunningProcess
    private let directory: [String]
    /// 程序文件和当前目录，已统一写法
    private let places: [UInt8]
    /// 每个参数的各种等价写法，已统一写法
    private let arguments: [UInt8]

    init(_ process: RunningProcess) {
        self.process = process
        directory = pathComponents(process.workingDirectory).map(normalizedName)
        places = Array(normalizedName(process.path + "\n" + process.workingDirectory).utf8)
        arguments = Array(normalizedName(process.arguments.flatMap(Self.spellings).joined(separator: "\n")).utf8)
    }

    /// 参数里路径的写法太多（`-I路径`、`--选项=路径`、逗号分隔……），不逐一解析选项，提到就算。
    ///
    /// 相对路径总是先退到某个共同的上级，再往下走到处理对象，所以整理掉多余的分隔符和 `..` 之后，
    /// 一定含有“处理对象去掉与当前目录相同的开头”这一段。进程启动后可能换过目录，所以再按主目录算一遍。
    func touches(_ path: RelativePath, home: HomeDirectory) -> Bool {
        let inHome = path.components.map(normalizedName)
        let full = pathComponents(home.path).map(normalizedName) + inHome
        let shared = zip(full, directory).prefix { $0 == $1 }.count
        let fromHome = inHome.joined(separator: "/")
        return Self.mentions(fromHome, in: places)
            || Self.mentions(fromHome, in: arguments)
            || Self.mentions(full.dropFirst(shared).joined(separator: "/"), in: arguments)
    }

    /// 出现了这段路径，而且不是更长名称的一部分。按字节找，不受组合符影响。
    private static func mentions(_ path: String, in text: [UInt8]) -> Bool {
        let wanted = Array(path.utf8)
        guard !wanted.isEmpty else { return false }
        return text.withUnsafeBytes { text in
            var start = 0
            while start < text.count, let found = memmem(text.baseAddress! + start, text.count - start, wanted, wanted.count) {
                let end = text.baseAddress!.distance(to: UnsafeRawPointer(found)) + wanted.count
                // 一个字符最多 4 字节
                guard let next = String(decoding: text[end..<min(end + 4, text.count)], as: UTF8.self).unicodeScalars.first,
                      next.properties.isAlphabetic || next.properties.numericType != nil || "._-".unicodeScalars.contains(next) else { return true }
                start = end
            }
            return false
        }
    }

    private static let separators = Set("=:,;|&()<>\"' \t\r\n".unicodeScalars)

    /// 原文，加上去掉转义、按常见分隔符拆开、整理掉 `//` `/./` `名称/../` 之后的写法
    private static func spellings(_ argument: String) -> [String] {
        var texts = [argument]
        if argument.utf8.contains(UInt8(ascii: "%")), let decoded = argument.removingPercentEncoding { texts.append(decoded) }
        if argument.utf8.contains(UInt8(ascii: "\\")) { texts.append(String(String.UnicodeScalarView(argument.unicodeScalars.filter { $0 != "\\" }))) }
        texts += texts.flatMap { text in
            ([text] + text.unicodeScalars.split(whereSeparator: separators.contains).map { String($0) })
                .filter { $0.utf8.contains(UInt8(ascii: "/")) }
                .flatMap { [tidied($0, droppingParents: false), tidied($0, droppingParents: true)] }
        }
        return texts
    }

    private static func tidied(_ text: String, droppingParents: Bool) -> String {
        var parts: [String] = []
        for part in pathComponents(text) where part != "." {
            if droppingParents, part == "..", let last = parts.last, last != ".." { parts.removeLast() } else { parts.append(part) }
        }
        return (isAbsolutePath(text) ? "/" : "") + parts.joined(separator: "/")
    }
}
