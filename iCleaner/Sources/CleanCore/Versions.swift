import Darwin
import Foundation

/// 按数字比较的版本号，1.10 大于 1.9。分不出先后时明确返回“相同”，不硬排。
struct ToolVersion: Hashable, Sendable {
    let numbers: [Int]
    /// 预发布标识，例如 `beta.10` 拆成两段
    var prerelease: [String] = []

    private static let prereleaseNames: Set<Substring> = ["alpha", "beta", "rc", "next", "canary", "preview", "pre", "dev", "nightly"]

    /// `2.1.358`，允许 `-beta.1`、`-rc2` 这类后缀。`-backup`、`-copy` 可能是用户自己留的，不认。
    static func semantic(_ name: String) -> ToolVersion? {
        let parts = name.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let numbers = numbers(parts[0]), numbers.count == 3 else { return nil }
        guard parts.count == 2 else { return ToolVersion(numbers: numbers) }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        let name = labels[0].prefix { $0.isASCII && $0.isLetter }, attached = labels[0].dropFirst(name.count)
        // `rc10` 拆成 `rc` 和 `10`，否则按文字比较会排在 `rc2` 前面
        let digits = (attached.isEmpty ? [] : [attached]) + labels.dropFirst()
        guard prereleaseNames.contains(name), digits.allSatisfy({ number($0) != nil }) else { return nil }
        return ToolVersion(numbers: numbers, prerelease: ([name] + digits).map(String.init))
    }

    /// cursor-agent：`2026.10.16-e3cb207`。哈希没有先后含义，只比较日期。
    static func dated(_ name: String) -> ToolVersion? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].split(separator: ".", omittingEmptySubsequences: false).map(\.count) == [4, 2, 2],
              let numbers = numbers(parts[0], allowsLeadingZeros: true), numbers[0] >= 2000,
              DateComponents(calendar: Calendar(identifier: .gregorian), year: numbers[0], month: numbers[1], day: numbers[2]).isValidDate,
              isHexadecimal(parts[1]) else { return nil }
        return ToolVersion(numbers: numbers)
    }

    /// Gradle：`8.11` 或 `8.11.1`
    static func gradle(_ name: String) -> ToolVersion? {
        guard let numbers = numbers(Substring(name)), (2...3).contains(numbers.count) else { return nil }
        return ToolVersion(numbers: numbers.count == 2 ? numbers + [0] : numbers)
    }

    private static func number(_ text: Substring, allowsLeadingZeros: Bool = false) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }), allowsLeadingZeros || text == "0" || text.first != "0" else { return nil }
        return Int(text)
    }

    private static func numbers(_ text: Substring, allowsLeadingZeros: Bool = false) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { number($0, allowsLeadingZeros: allowsLeadingZeros) }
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
    /// 各个入口最终启动的程序，以及它相对主目录的位置。判断“当前版本”只看它，只是路过某个版本目录不算。
    private var programs: [(id: FileID, path: RelativePath?)] = []
    /// 正常入口经过的每一处，相对主目录。路过的也不能清，否则入口会断。
    private var passed: [RelativePath] = []
    /// 断开的、或指向的东西不能启动的入口，经过的每一处
    private var broken: [RelativePath] = []
    /// 第一个说不清的入口或目录。不为 nil 时不能判断哪些东西没人用。
    private(set) var problem: String?

    init(directories: [String], home: HomeDirectory) {
        for directory in directories {
            let parts = pathComponents(directory), homeParts = pathComponents(home.path)
            let label = parts.starts(with: homeParts) ? "~/" + parts.dropFirst(homeParts.count).joined(separator: "/") : directory
            do {
                let handle = try DirectoryHandle.open(absolutePath: directory)
                for (name, listed) in try handle.entries() {
                    // 有人用 Git 管理自己的脚本目录。`.git` 目录不是启动入口，也不能进去看
                    if PathPolicy.isForbiddenName(name), listed == .directory || listed == .file { continue }
                    guard try handle.metadata(name).kind == .symlink else { continue }
                    let trace = LinkTrace(path: handle.path + "/" + name, home: home)
                    let places = try trace.places.compactMap { place in
                        try place.inHome.map { try RelativePath($0) }
                    }
                    switch trace.end {
                    case .program(let id):
                        programs.append((id, try trace.endInHome.map { try RelativePath($0) }))
                        passed += places
                    case .other, .broken: broken += places
                    case .unknown: problem = problem ?? label + "/" + name
                    }
                }
            } catch FileSystemError.notFound(directory) {
                continue
            } catch {
                // 枚举中途有条目消失也算读不全，宁可这次不清
                problem = problem ?? label
            }
        }
    }

    func launches(_ program: FileID) -> Bool { programs.contains { $0.id == program } }

    /// 位于 `root` 之内、有入口在启动的程序
    func programs(inside root: RelativePath) -> [FileID] {
        programs.filter { $0.path.map { Self.isInside($0, root) } ?? false }.map(\.id)
    }

    /// `root` 之内有没有断开的入口。有的话说不清用户平时启动的是哪个版本。
    func hasBroken(inside root: RelativePath) -> Bool { broken.contains { Self.isInside($0, root) } }

    /// 有没有入口（包括断开的）指向 `path` 或它里面，或者中途经过
    func refers(to path: RelativePath) -> Bool { (passed + broken).contains { Self.isInside($0, path) } }

    /// 用宽松写法比较：这里只用来拦截，多拦无妨
    private static func isInside(_ path: RelativePath, _ root: RelativePath) -> Bool {
        path.components.count >= root.components.count
            && zip(root.components, path.components).allSatisfy { normalizedName($0) == normalizedName($1) }
    }
}

/// 找出 `~/Work` 里各个项目正在用的 Gradle 版本。
/// 除了 iCleaner 自己的配置，这是扫描中唯一读取文件内容的地方，只读 `gradle-wrapper.properties`。
struct GradleProjects {
    private(set) var versions: Set<ToolVersion> = []
    /// 有目录读不出来，或有项目看不懂用的是哪个版本，就为 false
    private(set) var isComplete = true

    private static let maximumDepth = 8
    private static let fileName = "gradle-wrapper.properties"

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
        for (name, listed) in try directory.entries() {
            // 只跳过这两种。隐藏目录不能跳过，工作树常放在 `.worktrees`、`.claude/worktrees` 里。
            if name.lowercased() == "node_modules" { continue }
            if PathPolicy.isForbiddenName(name) {
                // 看着像 `.git` 但不是，既不能进去，也说不清里面有没有项目
                if name.lowercased() != ".git" { isComplete = false }
                continue
            }
            do {
                let kind = try listed ?? directory.metadata(name).kind
                if kind == .directory, depth < Self.maximumDepth {
                    try visit(directory.openChild(name), depth: depth + 1)
                } else if normalizedName(name) == Self.fileName {
                    // 名称可能只是看着像：Gradle 按标准名能读到的就是这个文件才算。是链接时同样算看不懂。
                    guard kind == .file, try directory.metadata(Self.fileName).id == directory.metadata(name).id,
                          let version = Self.version(in: String(decoding: try directory.readFile(Self.fileName), as: UTF8.self)) else {
                        isComplete = false
                        continue
                    }
                    versions.insert(version)
                }
            } catch FileSystemError.crossesVolume {
                continue
            } catch is FileSystemError {
                isComplete = false
            }
        }
    }

    /// `distributionUrl=https\://services.gradle.org/distributions/gradle-9.8.2-all.zip`
    /// 只认没有歧义的标准写法。重复、续行、转义的键、带查询串的地址、自定义发行包都当作看不懂。
    static func version(in properties: String) -> ToolVersion? {
        // 这些字符在 Java 和 Swift 里的换行含义不同
        let ambiguous: Set<Unicode.Scalar> = ["\0", "\u{B}", "\u{C}", "\u{85}", "\u{2028}", "\u{2029}"]
        guard !properties.unicodeScalars.contains(where: ambiguous.contains) else { return nil }

        var urls: [Substring] = []
        for raw in properties.split(whereSeparator: \.isNewline) {
            let start = raw.drop { " \t".contains($0) }
            if start.hasPrefix("#") || start.hasPrefix("!") { continue }
            // 注释以外只认 ASCII：组合符会和前面的 `=`、`?`、`/` 并成一个字符，让下面的判断看漏
            guard raw.utf8.allSatisfy({ $0 < 128 }) else { return nil }
            let line = start.trimmingCharacters(in: .whitespaces)
            guard !line.hasSuffix("\\") else { return nil }
            let key = line.prefix { !"=: \t".contains($0) }
            guard !key.contains("\\") else { return nil }
            if key == "distributionUrl" { urls.append(line.dropFirst(key.count)) }
        }
        guard urls.count == 1 else { return nil }
        let blank: (Character) -> Bool = { " \t".contains($0) }
        var url = urls[0].drop(while: blank)
        if let separator = url.first, "=:".contains(separator) { url = url.dropFirst().drop(while: blank) }

        let plain = url.replacing("\\:", with: ":")
        guard plain.utf8.starts(with: "https://".utf8), !plain.contains(where: { "\\?#% \t".contains($0) }), let file = pathComponents(plain).last else { return nil }
        return distribution(file).flatMap { ["bin.zip", "all.zip"].contains($0.kind) ? ToolVersion.gradle($0.version) : nil }
    }

    /// 拆开 `gradle-<版本>-<类型>`，多一段少一段都不认
    static func distribution(_ name: some StringProtocol) -> (version: String, kind: String)? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "gradle" else { return nil }
        return (String(parts[1]), String(parts[2]))
    }
}

/// 只认 ASCII。系统的 `isHexDigit` 连全角数字也算。
func isHexadecimal(_ text: some StringProtocol) -> Bool { !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isHexDigit } }
