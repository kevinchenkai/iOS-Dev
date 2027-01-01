import Foundation

public enum CleanAction: String, Sendable {
    /// 没有执行入口
    case reportOnly
    /// 进废纸篓，可找回
    case trash
    /// 直接删除，无法撤销
    case delete
}

/// 一条清理规则。范围和处理方式写死在代码里，配置只能收窄。
public struct CleanRule: Identifiable, Sendable {
    enum Selector: Sendable {
        /// 根目录下名称符合条件的直属子项
        case children(kinds: Set<FileNode.Kind>, matching: @Sendable (String) -> Bool)
        case claudeVersions
        case cursorVersions
    }

    public let id: String
    public let title: String
    /// 清理的代价，或者只报告的原因
    public let note: String
    public let root: RelativePath
    public let action: CleanAction
    public let selectedByDefault: Bool
    /// 最近这么多小时内变动过的不处理
    public let minIdleHours: Int
    /// 至少保留几个最新版本，只对版本类规则有效
    public let keepLatest: Int
    let tools: [ToolSignature]
    let selector: Selector

    init(
        _ id: String, _ title: String, root: String, action: CleanAction,
        selected: Bool = false, minIdleHours: Int = 1, keepLatest: Int = 0,
        tools: [ToolSignature] = [], note: String, selector: Selector
    ) {
        self.id = id
        self.title = title
        self.note = note
        // 根目录都是代码里的常量，写错了应当立刻发现
        self.root = try! RelativePath(root)
        self.action = action
        self.selectedByDefault = selected
        self.minIdleHours = minIdleHours
        self.keepLatest = keepLatest
        self.tools = tools
        self.selector = selector
    }
}

public enum RuleCatalog {
    /// 精确规格见方案 3.1、3.2，两边要同步修改
    public static let all: [CleanRule] = executable + reportOnly

    static let executable: [CleanRule] = [
        CleanRule(
            "claude-cli-versions", "Claude CLI 旧版本", root: ".local/share/claude/versions", action: .trash,
            selected: true, minIdleHours: 24, keepLatest: 2,
            note: "保留最新 2 个、当前启动的和正在运行的版本", selector: .claudeVersions
        ),
        CleanRule(
            "cursor-agent-versions", "cursor-agent 旧版本", root: ".local/share/cursor-agent/versions", action: .trash,
            selected: true, minIdleHours: 24,
            note: "包括没下载完的更新残留；保留当前版本", selector: .cursorVersions
        ),
        CleanRule(
            "homebrew-downloads", "Homebrew 下载缓存", root: "Library/Caches/Homebrew/downloads", action: .delete,
            selected: true, tools: [.homebrew],
            note: "需要时会重新下载", selector: .children(kinds: [.file]) { !normalizedName($0).hasSuffix(".incomplete") }
        ),
        CleanRule(
            "npm-cacache", "npm 下载缓存", root: ".npm", action: .delete,
            selected: true, tools: [.npm],
            note: "需要时会重新下载；不含 npx 缓存", selector: .children(kinds: [.directory]) { $0 == "_cacache" }
        ),
        CleanRule(
            "pip-http", "pip 下载缓存", root: "Library/Caches/pip", action: .delete,
            selected: true, tools: [.pip],
            note: "需要时会重新下载；不动本地构建的 wheel", selector: .children(kinds: [.directory]) { ["http", "http-v2"].contains($0) }
        ),
        CleanRule(
            "node-gyp-headers", "node-gyp 头文件缓存", root: "Library/Caches/node-gyp", action: .delete,
            selected: true, tools: [.nodeGyp, .npm],
            note: "编译原生模块时会重新下载", selector: .children(kinds: [.directory]) { ToolVersion.semantic($0) != nil }
        ),
        CleanRule(
            "playwright-browsers", "Playwright 浏览器", root: "Library/Caches/ms-playwright", action: .trash,
            tools: [.playwright],
            note: "不会自动恢复，要手动运行 playwright install 重装", selector: .children(kinds: [.directory], matching: isPlaywrightBrowser)
        ),
        CleanRule(
            "puccinialin-toolchain", "puccinialin 的 Rust 工具链", root: "Library/Caches/puccinialin", action: .trash,
            tools: [.puccinialin],
            note: "离线时无法重建，下次构建要重新下载", selector: .children(kinds: [.directory]) { !$0.hasPrefix(".") }
        ),
    ]

    static let reportOnly: [CleanRule] = [
        report("lark-update", "飞书更新目录", root: "Library/Application Support/LarkShell/update",
               note: "里面有更新器本身，删了可能无法更新"),
        report("shipit-staging", "应用更新暂存（ShipIt）", root: "Library/Caches",
               note: "可能是等应用退出后安装的更新") { normalizedName($0).hasSuffix(".shipit") },
        report("baidu-pending", "百度网盘更新包", root: "Library/Application Support/Caches/baidunetdisk-updater",
               note: "可能是等应用退出后安装的更新"),
        report("ynote-pending", "有道云笔记更新包", root: "Library/Application Support/Caches/ynote-desktop-updater",
               note: "可能是等应用退出后安装的更新"),
        report("gemini-updates", "Gemini 更新包", root: "Library/Caches/com.google.GeminiMacOS/Updates",
               note: "可能是等应用退出后安装的更新"),
        report("google-updater-crx", "Google 更新器缓存", root: "Library/Application Support/Google/GoogleUpdater",
               note: "多个 Google 应用共用") { $0 == "crx_cache" },
        report("agy-old", "agy 旧程序", root: ".local/bin",
               note: "可能是升级失败时的回退版本") { $0.hasPrefix("agy.") && $0.hasSuffix(".old") },
        report("npx-cache", "npx 缓存", root: ".npm",
               note: "正在运行的 MCP 服务可能用着") { $0 == "_npx" },
        report("conda-pkgs", "conda 包缓存", root: "miniconda3",
               note: "硬链接多，实际释放量远小于占用") { $0 == "pkgs" },
    ]

    private static func report(
        _ id: String, _ title: String, root: String, note: String,
        matching: @escaping @Sendable (String) -> Bool = { _ in true }
    ) -> CleanRule {
        CleanRule(id, title, root: root, action: .reportOnly, minIdleHours: 0, note: note,
                  selector: .children(kinds: [.file, .directory], matching: matching))
    }

    /// `chromium-1187`、`chromium_headless_shell-1187`、`ffmpeg-1011`
    @Sendable private static func isPlaywrightBrowser(_ name: String) -> Bool {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 2
            && !parts[0].isEmpty && parts[0].allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_") }
            && !parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && $0.isNumber }
    }
}
