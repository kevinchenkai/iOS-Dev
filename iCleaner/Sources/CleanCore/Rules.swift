import Foundation

/// 分档决定处理方式和默认是否勾选，规则不能单独指定
public enum CleanTier: Int, Sendable, CaseIterable {
    /// 需要时会自动重新下载或生成
    case rebuildable = 1
    /// 已被新版本取代，或没下载完的残留
    case leftovers = 2
    /// 程序判断不了值不值得清，列出影响由用户决定
    case yourCall = 3
    /// 只显示大小，没有执行入口
    case viewOnly = 4

    public var title: String {
        switch self {
        case .rebuildable: "放心清理"
        case .leftovers: "旧版本与残留"
        case .yourCall: "由你决定"
        case .viewOnly: "只看大小"
        }
    }

    public var action: CleanAction {
        switch self {
        case .rebuildable: .delete
        case .leftovers, .yourCall: .trash
        case .viewOnly: .reportOnly
        }
    }

    public var selectedByDefault: Bool { self == .rebuildable || self == .leftovers }
}

public enum CleanAction: String, Sendable {
    /// 没有执行入口
    case reportOnly
    /// 进废纸篓，可找回；清空废纸篓后才释放空间
    case trash
    /// 直接删除，无法撤销
    case delete
}

/// 一条清理规则。范围和分档写死在代码里，配置只能收窄。
public struct CleanRule: Identifiable, Sendable {
    typealias NameFilter = @Sendable (String) -> Bool

    enum Selector: Sendable {
        /// 根目录下名称符合条件的直属子项。`listsOthers` 为真时，不符合的也列出来并说明跳过
        case children(kinds: Set<FileNode.Kind>, listsOthers: Bool, matching: NameFilter)
        /// 再深一层：`根目录/<上级>/<子项>`
        case nested(parent: NameFilter, matching: NameFilter)
        /// 没有版本号、只能按时间判断的编译缓存，保留最近用过的几个
        case byRecency(matching: NameFilter)
        /// 和启动入口放在一起的旧程序文件
        case launcherFiles(matching: NameFilter)
        case claudeVersions
        case cursorVersions
        case grokVersions
        /// 没有项目在用的旧版本，或者正在用的版本与公共缓存
        case gradleUnused, gradleInUse
    }

    public let id: String
    public let title: String
    public let tier: CleanTier
    public let root: RelativePath
    /// 是什么、清了会怎样；只看大小的规则写不清理的原因
    public let note: String
    /// 最近这么多小时内变动过的不处理
    public let minIdleHours: Int
    /// 至少保留几个最新版本；0 表示这条规则不按版本保留
    public let keepLatest: Int
    /// 清理前必须退出的应用，例如 `Claude.app`
    let apps: [String]
    let tools: [ToolSignature]
    let selector: Selector

    public var action: CleanAction { tier.action }

    init(
        _ tier: CleanTier, _ id: String, _ title: String, root: String,
        minIdleHours: Int = 1, keepLatest: Int = 0,
        apps: [String] = [], tools: [ToolSignature] = [],
        note: String, selector: Selector
    ) {
        self.tier = tier
        self.id = id
        self.title = title
        // 根目录都是代码里的常量，写错了应当立刻发现
        self.root = try! RelativePath(root)
        self.note = note
        self.minIdleHours = minIdleHours
        self.keepLatest = keepLatest
        self.apps = apps
        self.tools = tools
        self.selector = selector
    }
}

/// 完整说明见 docs/cleaning-rules.md，两边要同步修改
public enum RuleCatalog {
    public static let all: [CleanRule] = rebuildable + leftovers + yourCall + viewOnly

    // MARK: 第 1 档　放心清理

    private static let rebuildable: [CleanRule] = [
        CleanRule(
            .rebuildable, "homebrew-downloads", "Homebrew 下载缓存", root: "Library/Caches/Homebrew/downloads",
            tools: [.homebrew], note: "安装包，需要时会重新下载",
            selector: .children(kinds: [.file], listsOthers: true, matching: isHomebrewDownload)
        ),
        CleanRule(
            .rebuildable, "npm-cacache", "npm 下载缓存", root: ".npm",
            tools: [.npm], note: "需要时会重新下载；不含 npx 缓存",
            selector: .children(kinds: [.directory], listsOthers: false) { $0 == "_cacache" }
        ),
        CleanRule(
            .rebuildable, "pip-http", "pip 下载缓存", root: "Library/Caches/pip",
            tools: [.pip], note: "需要时会重新下载；不动本地构建的 wheel",
            selector: .children(kinds: [.directory], listsOthers: false) { ["http", "http-v2"].contains($0) }
        ),
        CleanRule(
            .rebuildable, "node-gyp-headers", "node-gyp 头文件缓存", root: "Library/Caches/node-gyp",
            tools: [.nodeGyp, .npm], note: "编译原生模块时会重新下载",
            selector: .children(kinds: [.directory], listsOthers: true) { ToolVersion.semantic($0) != nil }
        ),
    ]

    // MARK: 第 2 档　旧版本与残留

    private static let leftovers: [CleanRule] = [
        CleanRule(
            .leftovers, "claude-cli-versions", "Claude CLI 旧版本", root: ".local/share/claude/versions",
            minIdleHours: 24, keepLatest: 2, note: "保留最新 2 个、当前启动的和正在运行的版本", selector: .claudeVersions
        ),
        CleanRule(
            .leftovers, "cursor-agent-versions", "cursor-agent 旧版本", root: ".local/share/cursor-agent/versions",
            minIdleHours: 24, keepLatest: 1, note: "包括没下载完的更新残留；保留当前版本", selector: .cursorVersions
        ),
        CleanRule(
            .leftovers, "grok-versions", "Grok CLI 旧版本", root: ".grok/downloads",
            minIdleHours: 24, keepLatest: 1, note: "保留当前版本", selector: .grokVersions
        ),
        CleanRule(
            .leftovers, "gradle-unused", "Gradle 旧版本", root: ".gradle",
            minIdleHours: 24, tools: [.gradle],
            note: "~/Work 里没有项目在用的旧版本；再用到时要联网重新下载", selector: .gradleUnused
        ),
        CleanRule(
            .leftovers, "cursor-code-cache", "Cursor 旧版编译缓存", root: "Library/Application Support/Cursor/CachedData",
            minIdleHours: 24, keepLatest: 2, apps: ["Cursor.app"], note: "每次更新留下一份，按变动时间保留最近 2 份；误清了下次启动会自动重建",
            selector: .byRecency(matching: isCommitHash)
        ),
        CleanRule(
            .leftovers, "vscode-code-cache", "VS Code 旧版编译缓存", root: "Library/Application Support/Code/CachedData",
            minIdleHours: 24, keepLatest: 2, apps: ["Visual Studio Code.app"], note: "每次更新留下一份，按变动时间保留最近 2 份；误清了下次启动会自动重建",
            selector: .byRecency(matching: isCommitHash)
        ),
    ]

    // MARK: 第 3 档　由你决定

    private static let yourCall: [CleanRule] = [
        CleanRule(
            .yourCall, "claude-desktop-cache", "Claude 桌面版网页缓存", root: "Library/Application Support/Claude",
            apps: ["Claude.app"], note: "不影响登录和会话；下次打开会慢一些并重新下载",
            selector: .children(kinds: [.directory], listsOthers: false, matching: isWebCache)
        ),
        CleanRule(
            .yourCall, "tencent-docs-cache", "腾讯文档网页缓存", root: "Library/Application Support/DocsDesktop",
            apps: ["TencentDocs.app"], note: "不影响登录和离线文档；下次打开会慢一些并重新下载",
            selector: .children(kinds: [.directory], listsOthers: false, matching: isWebCache)
        ),
        CleanRule(
            .yourCall, "tencent-docs-user-cache", "腾讯文档账号缓存", root: "Library/Application Support/TDAppDesktop/users",
            apps: ["TencentDocs.app"], note: "只含网页缓存，不动离线数据；下次打开会重新下载",
            selector: .nested(parent: { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }, matching: isWebCache)
        ),
        CleanRule(
            .yourCall, "gradle-in-use", "Gradle 当前缓存", root: ".gradle",
            tools: [.gradle], note: "项目正在用；清了之后首次编译要联网重新下载，会慢很多", selector: .gradleInUse
        ),
        CleanRule(
            .yourCall, "playwright-browsers", "Playwright 浏览器", root: "Library/Caches/ms-playwright",
            tools: [.playwright], note: "不会自动恢复，要手动运行 playwright install 重装",
            selector: .children(kinds: [.directory], listsOthers: true, matching: isPlaywrightBrowser)
        ),
        CleanRule(
            .yourCall, "puccinialin-toolchain", "puccinialin 的 Rust 工具链", root: "Library/Caches/puccinialin",
            tools: [.puccinialin], note: "离线时无法重建，下次构建要重新下载",
            selector: .children(kinds: [.directory], listsOthers: false) { !$0.hasPrefix(".") }
        ),
        CleanRule(
            .yourCall, "npx-cache", "npx 缓存", root: ".npm/_npx",
            minIdleHours: 24, tools: [.npm], note: "MCP 服务等工具的安装副本；正在运行的会跳过，其余下次启动时重新下载",
            selector: .children(kinds: [.directory], listsOthers: true) { $0.count == 16 && isHexadecimal($0) }
        ),
        CleanRule(
            .yourCall, "baidu-update", "百度网盘更新包", root: "Library/Application Support/Caches/baidunetdisk-updater/pending",
            minIdleHours: 24, apps: ["BaiduNetdisk_mac.app", "ShipIt"], note: unverifiedUpdateNote,
            selector: .children(kinds: [.file], listsOthers: true, matching: isUpdatePackage)
        ),
        CleanRule(
            .yourCall, "ynote-update", "有道云笔记更新包", root: "Library/Application Support/Caches/ynote-desktop-updater/pending",
            minIdleHours: 24, apps: ["有道云笔记.app", "ShipIt"], note: unverifiedUpdateNote,
            selector: .children(kinds: [.file], listsOthers: true, matching: isUpdatePackage)
        ),
        CleanRule(
            .yourCall, "gemini-update", "Gemini 更新包", root: "Library/Caches/com.google.GeminiMacOS/Updates",
            minIdleHours: 24, apps: ["Gemini.app", "ShipIt"], note: unverifiedUpdateNote,
            selector: .children(kinds: [.file], listsOthers: true, matching: isUpdatePackage)
        ),
        shipIt("claude", "Claude", "com.anthropic.claudefordesktop", app: "Claude.app"),
        shipIt("baidu", "百度网盘", "com.baidu.BaiduNetdisk-mac", app: "BaiduNetdisk_mac.app"),
        shipIt("github", "GitHub Desktop", "com.github.GitHubClient", app: "GitHub Desktop.app"),
        shipIt("vscode", "VS Code", "com.microsoft.VSCode", app: "Visual Studio Code.app"),
        shipIt("tencent-docs", "腾讯文档", "com.tencent.mac.tdappdesktop", app: "TencentDocs.app"),
        shipIt("cursor", "Cursor", "com.todesktop.230313mzl4w4u92", app: "Cursor.app"),
        shipIt("ynote", "有道云笔记", "ynote-desktop", app: "有道云笔记.app"),
        CleanRule(
            .yourCall, "agy-old", "agy 旧程序", root: ".local/bin",
            minIdleHours: 24, note: "可能是升级失败时的回退版本，确认 agy 能正常启动再清；有启动入口指向的会保留",
            selector: .launcherFiles { $0.hasPrefix("agy.") && $0.hasSuffix(".old") && $0.count > "agy..old".count }
        ),
    ]

    private static let updateNote = "可能是等应用退出后安装的更新；清了最多是重新下载一次"
    /// 还没见过真实样本的更新目录
    private static let unverifiedUpdateNote = "按文件名认出的安装包，没有核对过内容；可能是等应用退出后安装的更新"

    /// 只处理 `update.*` 子目录，不动状态文件和日志
    private static func shipIt(_ id: String, _ name: String, _ bundleID: String, app: String) -> CleanRule {
        CleanRule(
            .yourCall, "shipit-" + id, name + " 更新包", root: "Library/Caches/\(bundleID).ShipIt",
            minIdleHours: 24, apps: [app, "ShipIt"], note: updateNote,
            selector: .children(kinds: [.directory], listsOthers: false) { $0.hasPrefix("update.") && $0.count > "update.".count }
        )
    }

    // MARK: 第 4 档　只看大小

    private static let viewOnly: [CleanRule] = [
        view("claude-vm", "Claude 桌面版虚拟机", root: "Library/Application Support/Claude", "vm_bundles",
             note: "里面有虚拟机的状态和文件，要在 Claude 里管理"),
        view("claude-sessions", "Claude Code 会话记录", root: ".claude", "projects",
             note: "历史对话，删了找不回来"),
        view("android-images", "Android 系统镜像", root: "Library/Android/sdk", "system-images",
             note: "用 Android Studio 的 SDK Manager 删除不用的版本"),
        view("android-avd", "Android 模拟器", root: ".android", "avd",
             note: "含模拟器里的数据，用 Device Manager 管理"),
        view("git-ai-data", "git-ai 数据库", root: ".git-ai", "internal",
             note: "正在使用的数据库，不能直接删文件"),
        view("xiezuo-images", "WPS 协作图片缓存", root: "Library/Application Support/xiezuo", "ImageCache",
             note: "聊天和文档里的图片，服务器上过期的找不回来"),
        view("huggingface-models", "Hugging Face 模型", root: ".cache/huggingface", "hub",
             note: "重新下载很慢，按需手动管理"),
        view("lark-update", "飞书更新目录", root: "Library/Application Support/LarkShell", "update",
             note: "里面是更新器本身，删了可能无法更新"),
        view("google-updater-crx", "Google 更新器缓存", root: "Library/Application Support/Google/GoogleUpdater", "crx_cache",
             note: "多个 Google 应用共用"),
        view("conda-pkgs", "conda 包缓存", root: "miniconda3", "pkgs",
             note: "硬链接多，实际释放量远小于占用"),
    ]

    private static func view(_ id: String, _ title: String, root: String, _ child: String, note: String) -> CleanRule {
        CleanRule(.viewOnly, id, title, root: root, minIdleHours: 0, note: note,
                  selector: .children(kinds: [.file, .directory], listsOthers: false) { $0 == child })
    }

    // MARK: 名称格式

    /// `<64 位哈希>--<文件名>`；没下载完的带 `.incomplete` 后缀
    @Sendable private static func isHomebrewDownload(_ name: String) -> Bool {
        guard let separator = name.range(of: "--") else { return false }
        let hash = name[..<separator.lowerBound]
        return hash.count == 64 && isHexadecimal(hash)
            && separator.upperBound < name.endIndex && !normalizedName(name).hasSuffix(".incomplete")
    }

    /// `chromium-1187`、`chromium_headless_shell-1187`
    @Sendable private static func isPlaywrightBrowser(_ name: String) -> Bool {
        let known: Set<Substring> = [
            "chromium", "chromium_headless_shell", "chromium_tip_of_tree", "chromium_tip_of_tree_headless_shell",
            "firefox", "firefox_beta", "webkit", "ffmpeg", "winldd", "android",
        ]
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 2 && known.contains(parts[0]) && !parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && $0.isNumber }
    }

    @Sendable private static func isCommitHash(_ name: String) -> Bool {
        name.count == 40 && isHexadecimal(name)
    }

    /// 没见过真实样本，只认常见的安装包格式；状态文件、目录和其他格式都跳过
    @Sendable private static func isUpdatePackage(_ name: String) -> Bool {
        !name.hasPrefix(".") && [".zip", ".dmg", ".pkg"].contains { name.lowercased().hasSuffix($0) }
    }

    /// Chromium 内核的标准缓存目录。不含 Service Worker、IndexedDB 等可能存有离线数据的目录。
    @Sendable private static func isWebCache(_ name: String) -> Bool {
        ["Cache", "Cache.noindex", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache"].contains(name)
    }
}
