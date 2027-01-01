import Darwin
import Foundation

/// 按数字比较的版本号，1.10 大于 1.9。分不出先后时明确返回“相同”，不硬排。
struct ToolVersion: Hashable, Sendable {
    let numbers: [Int]
    /// 预发布标识，例如 `beta.10` 拆成两段
    var prerelease: [String] = []

    /// `2.1.358`，允许 `-beta.1` 后缀
    static func semantic(_ name: String) -> ToolVersion? {
        let parts = name.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let numbers = numbers(parts[0]), numbers.count == 3 else { return nil }
        guard parts.count == 2 else { return ToolVersion(numbers: numbers) }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return nil }
        return ToolVersion(numbers: numbers, prerelease: labels.map(String.init))
    }

    /// cursor-agent：`2026.10.16-e3cb207`。哈希没有先后含义，只比较日期。
    static func dated(_ name: String) -> ToolVersion? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let numbers = numbers(parts[0]), numbers.count == 3, numbers[0] >= 2000,
              !parts[1].isEmpty, parts[1].allSatisfy(\.isHexDigit) else { return nil }
        return ToolVersion(numbers: numbers)
    }

    /// Gradle：`8.11` 或 `8.11.1`
    static func gradle(_ name: String) -> ToolVersion? {
        guard let numbers = numbers(Substring(name)), (2...3).contains(numbers.count) else { return nil }
        return ToolVersion(numbers: numbers.count == 2 ? numbers + [0] : numbers)
    }

    private static func numbers(_ text: Substring) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } ? Int($0) : nil }
        return values.count == parts.count ? values : nil
    }

    func compare(_ other: ToolVersion) -> ComparisonResult {
        for (a, b) in zip(numbers, other.numbers) where a != b { return a < b ? .orderedAscending : .orderedDescending }
        // 同号时，预发布版早于正式版
        if prerelease.isEmpty != other.prerelease.isEmpty { return prerelease.isEmpty ? .orderedDescending : .orderedAscending }
        for (a, b) in zip(prerelease, other.prerelease) where a != b {
            switch (Int(a), Int(b)) {
            case (let x?, let y?): return x < y ? .orderedAscending : .orderedDescending
            case (_?, nil): return .orderedAscending
            case (nil, _?): return .orderedDescending
            case (nil, nil): return a < b ? .orderedAscending : .orderedDescending
            }
        }
        if prerelease.count != other.prerelease.count { return prerelease.count < other.prerelease.count ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }
}

/// 启动入口：`~/.local/bin` 等目录里的链接各自指向哪里
struct LauncherIndex {
    /// 相对主目录的目标路径。每个入口记录两个：链接上写的，以及一路解析到底的真实位置。
    private(set) var targets: [RelativePath] = []
    /// 有任何一处读不出来就为 false，此时不能判断哪些版本没人用
    private(set) var isComplete = true

    init(directories: [String], home: HomeDirectory) {
        for directory in directories {
            let handle: DirectoryHandle
            do {
                handle = try DirectoryHandle.open(absolutePath: directory)
            } catch FileSystemError.notFound {
                continue
            } catch {
                isComplete = false
                continue
            }
            do {
                for name in try handle.entryNames() where try handle.metadata(name).kind == .symlink {
                    let written = try handle.readLink(name)
                    if let target = Self.resolve(written, from: handle.path, home: home.path) { targets.append(target) }
                    // 入口可能经过好几层链接才到实际版本
                    if let resolved = realpath(handle.path + "/" + name, nil) {
                        defer { free(resolved) }
                        if let target = Self.resolve(String(cString: resolved), from: "/", home: home.path) { targets.append(target) }
                    } else if errno != ENOENT {
                        isComplete = false
                    }
                }
            } catch {
                // 枚举中途有条目消失也算不完整，宁可这次不清
                isComplete = false
            }
        }
    }

    /// 只按字面计算链接目标，不访问文件；主目录以外的目标与规则无关，返回 nil
    static func resolve(_ target: String, from directory: String, home: String) -> RelativePath? {
        let parts = lexicalComponents(target, from: directory)
        let homeParts = home.split(separator: "/").map(String.init)
        guard parts.count > homeParts.count, zip(homeParts, parts).allSatisfy(isSameName) else { return nil }
        return try? RelativePath(Array(parts.dropFirst(homeParts.count)))
    }

    static func lexicalComponents(_ target: String, from directory: String) -> [String] {
        var parts: [String] = []
        for part in ((target.hasPrefix("/") ? "" : directory + "/") + target).split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) }
        }
        return parts
    }

    /// 指向 `root` 之内的入口，返回各自在 `root` 下的剩余路径（已统一写法，可直接比较）
    func targets(inside root: RelativePath) -> [[String]] {
        targets.compactMap { target in
            guard target.components.count > root.components.count,
                  zip(root.components, target.components).allSatisfy(isSameName) else { return nil }
            return target.components.dropFirst(root.components.count).map(normalizedName)
        }
    }
}

func isSameName(_ a: String, _ b: String) -> Bool { normalizedName(a) == normalizedName(b) }

/// 找出 `~/Work` 里各个项目正在用的 Gradle 版本。
/// 这是扫描中唯一读取文件内容的地方，只读 `gradle-wrapper.properties`。
struct GradleProjects {
    private(set) var versions: Set<String> = []
    private(set) var isComplete = true

    private static let maximumDepth = 8
    private static let skipped: Set<String> = ["node_modules", "build", "DerivedData", "Pods", "venv"]

    init(home: HomeDirectory) throws {
        do {
            try visit(home.handle.openChild("Work"), depth: 1)
        } catch FileSystemError.notFound {
            return
        } catch is FileSystemError {
            isComplete = false
        }
    }

    private mutating func visit(_ directory: DirectoryHandle, depth: Int) throws {
        try Task.checkCancellation()
        // 工作目录里条目很多，逐个查元数据会慢几秒；这里只需要知道是不是目录
        for (name, listed) in try directory.entries() where !name.hasPrefix(".") && !Self.skipped.contains(name) {
            do {
                let kind = try listed ?? directory.metadata(name).kind
                if kind == .directory, depth < Self.maximumDepth {
                    try visit(directory.openChild(name), depth: depth + 1)
                } else if kind == .file, name == "gradle-wrapper.properties" {
                    if let version = Self.version(in: try directory.readSmallFile(name)) { versions.insert(version) } else { isComplete = false }
                }
            } catch FileSystemError.crossesVolume {
                continue
            } catch is FileSystemError {
                isComplete = false
            }
        }
    }

    /// `distributionUrl=https\://services.gradle.org/distributions/gradle-9.8.2-all.zip`
    static func version(in properties: String) -> String? {
        for line in properties.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("distributionUrl"), let file = line.split(separator: "/").last else { continue }
            let parts = file.split(separator: "-")
            guard parts.count >= 3, parts[0] == "gradle" else { return nil }
            return String(parts[1])
        }
        return nil
    }
}
