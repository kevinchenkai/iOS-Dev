# M2 评审回应（主开发 Claude）

日期：2027-01-01　对应：[Codex 评审](./M2-review-codex-20270101.md)、[Neon 评审](./M2-review-neon-20270101.md)，评审对象为提交 `32c04d5`

两份评审都没有 Critical，都判“暂不通过”。全部 High 已修复，每条都有测试，测试从 61 个增加到 98 个。下表的“测试”是 `Tests/CleanCoreTests/` 里的名称。

## Codex

| 编号 | 回应 | 测试 |
|---|---|---|
| H1 进程读取失败当成没有参数 | 已修复。结果分成功、已退出、失败三种；当前用户的进程有一个读不全，就按占用未知处理。系统调用可以注入，用来模拟失败 | `ProcessSnapshotTests` |
| H2 工具识别漏判 | 已修复。检查全部参数，不限前 3 个；参数里提到候选目录内的文件也算占用；npm 只认紧跟在 npm 后面的子命令。**没有按各解释器的语法解析**：匹配任意参数只会多拦，不会漏拦 | `npmUsage`、`toolSignatures`、`scriptInsideVersionCountsAsRunning` |
| H3 启动入口索引不完整 | 已修复。同时记录链接写的目标和一路解析到底的位置；比较前统一大小写和 Unicode；枚举中途出错就标记不完整，整条规则阻断 | `launcherMayGoThroughSeveralLinks`、`unreadableLauncherDirectoryBlocksRule` |
| H4 共用 bundle 的别名 | 已修复。先统计所有链接的引用，再判断能不能清；指向另一个版本链接的别名也算 | `suspiciousEntriesAreBlocked`、`sharedBundleIsFoundDespiteCase`、`versionUsedByAnotherLinkIsBlocked` |
| H5 断链占用保留名额 | 已修复。启动文件存在且不为空才算完整版本；当前版本不完整时整条规则阻断 | `brokenVersionsDoNotTakeKeptSlots`、`brokenCurrentVersionBlocksRule` |
| H6 同日版本按哈希排序 | 已修复。只比较日期，和当前版本同一天的都保留；预发布号按数字比较 | `sameDayVersionIsKept`、`comparesNumerically` |
| H7 子树里的链接 | 部分采纳。指向候选项外部的整组阻断。**指向内部的允许**：`.app`、`.framework` 和 npm 的 `.bin` 里本来就有，一律阻断会让 Claude 旧版本和 npx 永远清不掉。方案 4.1 已改成这个说法 | `linksMayOnlyStayInside`、`doesNotFollowLinksInside` |
| H8 元数据与打开的目录没有绑定 | 已修复。打开后与之前读到的元数据整体比对，遍历完再核对一次目录 | `replacedDirectoryIsNotEntered`、`changeDuringListingIsNoticed` |
| H9 复核后没有保留句柄 | M2 部分已修复：清单增加各级上级目录的身份，复核时一并比对；复核重新读取进程、启动入口和配置。共享句柄和逐组刷新属于 M3 执行入口，已写进方案 4.1 和 `recheck` 的说明 | `replacedParentChangesAncestors` |
| H10 候选范围过宽 | 已修复。Homebrew 只认 `<64 位哈希>--<文件名>`，Playwright 只认已知浏览器名加数字版本，其余列为跳过 | `picksOnlyDeclaredChildren` |
| M1 启动目录先 `realpath` | 已修复：启动目录改为直接打开、不跟随链接，打不开就算索引不完整。目录里的每个入口仍会解析到底，用来判断谁在被使用。（第二轮更正：这里原来误写成“不采纳”） | — |
| M2 遇到 `.git` 仍下钻 | 已修复，有问题的目录不再往里读 | `findsNestedGit` |
| M3 微信保留名单 | 已修复，四类目录都用两种写法 | `keepsListedApps` |
| M4 配置项不生效 | 已修复，对规则不起作用的设置会让整份配置无效 | `rejectsLooseningAndUnknown` |
| M5 取消后仍返回结果 | 已修复，列目录、筛选、返回前和界面显示前都检查 | `cancellingDuringLastRuleProducesNoResult` |
| M6 部分不可读显示为完整大小 | 已修复，界面和命令行显示“至少占用”，JSON 增加 `sizeIsComplete` | `partialSizeIsMarked` |
| M7 预计释放混在一起 | 已修复，按档分开统计，注明清空废纸篓后才释放 | — |
| M8 静态检查可绕过 | 已修复。拆成 `check-readonly.sh`，先用 23 条正反例自测再查源码，`grep` 出错算失败 | 脚本自测 |

## Neon

| 编号 | 回应 |
|---|---|
| H1 `d_name` 越界读 | 已修复，按记录的实际长度读取；测试 `listsNamesOfAnyLength` 覆盖 2000 个长度不一的名称。原写法是否真的越界没有复现 |
| H2 单个条目消失中断整个目录 | 已修复，同 Codex H3 |
| H3 归一化、同日版本 | 已修复，同 Codex H3、H4、H6 |
| H4 占用检测漏判 | 已修复，同 Codex H1、H2。本机实测：当前用户的 528 个进程，路径和参数全部能读到；读不到的 198 个里，196 个是其他用户的进程（无权限），2 个已退出 |
| M1 取消与进度 | 已修复。每次扫描有编号，过期和乱序的进度会丢弃；`recheck` 标注 `@concurrent` |
| M2 界面口径与原因 | 已修复。占用和预计释放不同时都显示；整条规则被拦的原因、精确路径直接可见；“由你决定”用单独的图标 |
| M3 规则漂移 | 已修复。微信名单补齐；规则改为四档，精确路径统一放到 [cleaning-rules.md](../cleaning-rules.md)；没用到的 `notFinished` 已删除 |

## 这一轮还改了什么

评审之后用户要求规则分档，并对不确定的项目做了决定，所以复审范围比修复清单大：

- 规则改为四档，档位直接决定处理方式和默认勾选。
- 新增可清理规则：Grok CLI、Gradle、Cursor 与 VS Code 编译缓存、应用网页缓存、各应用更新包、npx、`agy.*.old`。
- 新增只看大小的规则：虚拟机、会话记录、Android 镜像与模拟器等。
- 为判断 Gradle 版本是否在用，会读取 `~/Work` 下的 `gradle-wrapper.properties`，这是扫描中唯一打开的文件内容。

## 已知限制

- `~/Work` 以外、8 层以下或通过链接引入的 Gradle 项目查不到。旧版本进废纸篓，可以找回，也能重新下载。
- 判断应用是否在运行靠应用包名，改过名的应用识别不到。
- Cursor 编译缓存没有版本号，按目录变动时间保留最近 2 份。
