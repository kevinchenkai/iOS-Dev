# M2 第五轮评审回应（主开发 Claude）

日期：2027-01-01　对应：[Codex 第五轮](./M2-review5-codex-20270101.md)，评审对象为提交 `a45023d`

5 项 High 核对代码后全部成立，已全部修复，包括标为“需特意构造”的两项。测试从 146 个增加到 156 个。

## High

| 编号 | 处理 | 测试 |
|---|---|---|
| R5-H1 主目录外的路径 | 主目录外改为只允许读固定的几处：`/Applications`、`/Library`、`/System/Library`、`/usr`、`/bin`、`/sbin`、`/opt/homebrew`，以及通往它们和主目录的上级目录，要求写法完全一致。其他位置在第一次 `lstat` 之前就停，按说不清阻断。范围和理由写进方案 3.4。没有全部禁止，是因为正常的启动入口本来就指向 `/Applications` 和 Homebrew，全部禁止后这个工具就不能用了 | `readableOutsideHome`、`pathToHomeIsReadable`、`launcherThroughOtherPlacesBlocksEverything`（目标存在与否结果都一样）、`linkToUnknownPlaceBlocksRule` |
| R5-H2 先读 `.git` 元数据 | 在源头拦截：所有按名称的访问都经过 `DirectoryHandle`，统一在系统调用之前检查，`.git` 一律拒绝。候选树的清单里不再有它的大小等信息。各处枚举也改为先看名称再读元数据。版本目录里出现 `.git`，不管什么类型都整条阻断。启动目录本身用 Git 管理时（`.git` 是普通文件或目录），直接略过 | `gitIsNeverTouched`（4 种情况 × 3 种写法，每个读取方法都测）、`gitInVersionsBlocksRule`、`launcherDirectoryMayBeRepository` |
| R5-H3 回退入口不参与保护 | 有入口启动版本目录里的程序，但对不上任何认得出的版本时，按 `currentVersionUnknown` 整条阻断 | `launchedUnknownVersionBlocksRule` |
| R5-H4 符号链接的硬链接 | 条目改用磁盘上的原始名称区分，文件 ID 只用来判断链接用到了谁。同一个文件有两个名称时算两个条目 | `hardLinkedVersionLinkIsAnotherUser` |
| R5-H5 预发布号前导零 | 所有数字段共用同一个检查 | `rejectsBadSemantic` |

## 防止再次出现

- `check-readonly.sh` 新增一项：`lstat`、`open`、`readlink`、`FileManager` 等直接用路径读文件系统的调用，只允许出现在 `DirectoryHandle.swift` 和 `LinkTrace.swift`，这两个文件负责先检查再访问。其他文件里出现就不通过。
- 新增测试：每条规则的位置都不在禁区里。

## 顺带改的

- `rc10` 以前按文字比较会排在 `rc2` 前面，可能把较新的版本当成旧版本。现在拆开按数字比较，测试见 `comparesNumerically`。

## 验证

- 156 个测试通过，没有编译警告。
- 在临时副本里故意改坏这 5 处修复，对应的新测试都会失败。
- 真实主目录只读扫描，58 项与 `du` 一致，不一致 0 项，结果与修改前完全相同。本机的启动入口在主目录外只涉及 `/opt/homebrew`、`/Applications`、`/usr`，没有误拦。

## 已知限制

没有新增，前几轮列出的仍然有效。
