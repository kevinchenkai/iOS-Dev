import Foundation

/// 跳过、保留或拒绝某一项的原因
public struct BlockReason: Hashable, Sendable {
    public enum Code: String, Sendable {
        // 路径与类型
        case forbiddenPath, keptApp, userKept, symlinkInPath, unexpectedKind, crossVolume
        case notOwned, locked, unknownType, unreadable, cloudPlaceholder, protectedInside, linkLeavesItem, tooDeep
        // 使用状态
        case inUse, appRunning, usageUnknown, changedRecently, updateInProgress
        // 版本判断
        case latestVersion, currentVersion, newerThanCurrent, sameDateAsCurrent, usedByProject, usedByLauncher, currentVersionUnknown
        case launchersUnreadable, linksUnreadable
        case unrecognizedName, unlinkedBundle, sharedBundle, incompleteInstall
        // 配置与复核
        case configInvalid, changedSinceScan
    }

    public let code: Code
    public let detail: String?
    /// 只要不再有新的变动，到这个时间就不再是问题。说不准的为 nil
    public let clearsAt: Date?

    public init(_ code: Code, _ detail: String? = nil, clearsAt: Date? = nil) {
        self.code = code
        self.detail = detail
        self.clearsAt = clearsAt
    }

    public var message: String {
        let text = switch code {
        case .forbiddenPath: "在禁区内"
        case .keptApp: "在保留名单里"
        case .userKept: "在你设置的保留路径里"
        case .symlinkInPath: "路径里有符号链接"
        case .unexpectedKind: "文件类型和预期不符"
        case .crossVolume: "在另一个磁盘卷上"
        case .notOwned: "不属于当前用户"
        case .locked: "已锁定或受系统保护"
        case .unknownType: "含有不明类型的文件"
        case .unreadable: "有内容无法读取"
        case .cloudPlaceholder: "含有未下载的云端文件"
        case .protectedInside: "里面有受保护的内容"
        case .linkLeavesItem: "里面有指向外部的链接"
        case .tooDeep: "目录层级过深"
        case .inUse: "正在使用"
        case .appRunning: "要先退出应用"
        case .usageUnknown: "无法确认是否正在使用"
        case .changedRecently: "最近刚变动过"
        case .updateInProgress: "可能正在更新"
        case .latestVersion: "属于要保留的最新版本"
        case .currentVersion: "当前启动的就是这个版本"
        case .newerThanCurrent: "比当前版本新"
        case .sameDateAsCurrent: "和当前版本同一天，分不出先后"
        case .usedByProject: "有项目在用"
        case .usedByLauncher: "有启动入口指向它"
        case .launchersUnreadable: "启动入口读不全，说不清有没有在用"
        case .linksUnreadable: "有链接读不出来，说不清有没有在用"
        case .currentVersionUnknown: "无法确认当前版本，判断不了哪些是旧版本"
        case .unrecognizedName: "名称不符合预期格式"
        case .unlinkedBundle: "没有对应的版本链接，可能正在安装"
        case .sharedBundle: "还有其他版本或链接在用"
        case .incompleteInstall: "安装不完整"
        case .configInvalid: "配置文件无效，已停用所有清理"
        case .changedSinceScan: "扫描之后发生了变化，请重新扫描"
        }
        guard let detail else { return text }
        return "\(text)：\(detail)"
    }
}
