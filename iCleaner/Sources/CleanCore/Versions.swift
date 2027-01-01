import Foundation

/// 按数字比较的版本号，1.10 大于 1.9
struct ToolVersion: Comparable, Hashable, Sendable {
    let numbers: [Int]
    let suffix: String

    /// Claude CLI 与 node-gyp：`2.1.358`，允许 `-beta.1` 后缀
    static func semantic(_ name: String) -> ToolVersion? {
        let parts = name.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let numbers = numbers(parts[0]), numbers.count == 3 else { return nil }
        guard parts.count == 2 else { return ToolVersion(numbers: numbers, suffix: "") }
        guard !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return nil }
        return ToolVersion(numbers: numbers, suffix: String(parts[1]))
    }

    /// cursor-agent：`2026.10.16-e3cb207`
    static func dated(_ name: String) -> ToolVersion? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let numbers = numbers(parts[0]), numbers.count == 3, numbers[0] >= 2000,
              !parts[1].isEmpty, parts[1].allSatisfy(\.isHexDigit) else { return nil }
        return ToolVersion(numbers: numbers, suffix: String(parts[1]))
    }

    private static func numbers(_ text: Substring) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { $0.allSatisfy { $0.isASCII && $0.isNumber } ? Int($0) : nil }
        return values.count == parts.count ? values : nil
    }

    static func < (a: ToolVersion, b: ToolVersion) -> Bool {
        if a.numbers != b.numbers { return a.numbers.lexicographicallyPrecedes(b.numbers) }
        // 同号时，预发布版早于正式版
        if a.suffix.isEmpty != b.suffix.isEmpty { return !a.suffix.isEmpty }
        return a.suffix < b.suffix
    }
}

/// 启动入口：`~/.local/bin` 等目录里的链接各自指向哪里
struct LauncherIndex {
    /// 相对主目录的目标路径
    private(set) var targets: [RelativePath] = []
    private(set) var isComplete = true

    init(directories: [String], home: HomeDirectory) {
        for directory in directories {
            do {
                guard let resolved = realpath(directory, nil) else { throw FileSystemError.current(directory) }
                defer { free(resolved) }
                let handle = try DirectoryHandle.open(absolutePath: String(cString: resolved))
                for name in try handle.entryNames() where try handle.metadata(name).kind == .symlink {
                    if let target = Self.resolve(try handle.readLink(name), from: handle.path, home: home.path) {
                        targets.append(target)
                    }
                }
            } catch FileSystemError.notFound {
                continue
            } catch {
                isComplete = false
            }
        }
    }

    /// 只按字面计算链接目标，不访问文件；主目录以外的目标与规则无关，返回 nil
    static func resolve(_ target: String, from directory: String, home: String) -> RelativePath? {
        var parts: [Substring] = []
        for part in ((target.hasPrefix("/") ? "" : directory + "/") + target).split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        let homeParts = home.split(separator: "/")
        guard parts.count > homeParts.count,
              zip(homeParts, parts).allSatisfy({ normalizedName(String($0)) == normalizedName(String($1)) }) else { return nil }
        return try? RelativePath(parts.dropFirst(homeParts.count).map(String.init))
    }

    /// 指向 `root` 之内的入口，返回各自在 `root` 下的剩余路径
    func targets(inside root: RelativePath) -> [[String]] {
        targets.compactMap { target in
            guard target.components.count > root.components.count,
                  zip(root.components, target.components).allSatisfy({ normalizedName($0) == normalizedName($1) }) else { return nil }
            return Array(target.components.dropFirst(root.components.count))
        }
    }
}
