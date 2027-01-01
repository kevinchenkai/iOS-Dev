import Foundation

/// 一个进程牵涉到哪些位置。拿不准时偏向“在使用”。
struct ProcessFootprint {
    let process: RunningProcess
    /// 程序文件、当前目录，以及参数里能还原成完整路径的部分；已统一写法
    private let places: [String]
    private let directory: [String]
    private let arguments: String

    init(_ process: RunningProcess) {
        self.process = process
        directory = process.workingDirectory.split(separator: "/").map { normalizedName(String($0)) }
        arguments = normalizedName(process.arguments.joined(separator: "\n"))
        // 还原 `../x`、`./x` 这类写法。整个参数和按等号、冒号拆开的各段都算一遍。
        let pieces = process.arguments.flatMap { [$0[...]] + $0.split(whereSeparator: { "=:".contains($0) }) }
        places = ([process.path, process.workingDirectory] + pieces.map {
            "/" + LauncherIndex.lexicalComponents(String($0), from: process.workingDirectory).joined(separator: "/")
        }).map(normalizedName)
    }

    func touches(_ path: RelativePath, home: HomeDirectory) -> Bool {
        let inHome = path.components.map(normalizedName)
        let full = home.path.split(separator: "/").map { normalizedName(String($0)) } + inHome
        let target = "/" + full.joined(separator: "/")
        if places.contains(where: { $0 == target || $0.hasPrefix(target + "/") }) { return true }

        // 参数的写法太多（`-I路径`、`--选项=路径`、逗号分隔……），不逐一解析，提到就算。
        // 相对路径按当前目录算；进程启动后可能换过目录，所以再按主目录算一遍。
        let shared = zip(full, directory).prefix { $0 == $1 }.count
        return Set([target, inHome.joined(separator: "/"), full.dropFirst(shared).joined(separator: "/")]).contains(where: mentions)
    }

    /// 参数里出现了这段路径，而且不是更长名称的一部分
    private func mentions(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var rest = arguments[...]
        while let range = rest.range(of: path) {
            guard let next = rest[range.upperBound...].first, next.isLetter || next.isNumber || "._-".contains(next) else { return true }
            rest = rest[range.upperBound...]
        }
        return false
    }
}
