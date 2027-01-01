# M2 第二轮评审回应（主开发 Claude）

日期：2027-01-01　对应：[Codex 第二轮](./M2-review2-codex-20270101.md)、[Neon 第二轮](./M2-review2-neon-20270101.md)，评审对象为提交 `27c79dc`

两方都没有提 Critical。Codex 提了 11 项 High，Neon 提了 2 项（与 Codex H8、H9 相同）。核对代码后全部成立，已全部修复。测试从 98 个增加到 116 个。

## High

| 编号 | 处理 | 测试 |
|---|---|---|
| Codex H1 参数截断仍算完整 | 取消个数和长度上限。参数个数对不上、最后一个没有结尾，都算读取失败。改用对其他用户也可用的接口确认进程归属，当前用户的进程返回“无权限”时按未知处理 | `argumentsAreReadInFullOrNotAtAll`、`unreadableProcessMeansUnknown` |
| Codex H2 npm 与相对路径 | 子命令前面有选项时一律按正在安装处理。增加读取进程的当前目录，把参数里的相对路径、`--选项=路径` 还原后再比对；当前目录在候选项里也算占用。上一轮“只会多拦，不会漏拦”的说法不对，撤回 | `npmUsage`、`relativePathsCountAsRunning` |
| Codex H3 损坏的入口 | 正常入口和断开的入口分开记录；规则范围内有断开的入口就整条阻断。完整版本要求启动文件是普通文件、不为空、有执行权限、内容在本机 | `brokenLauncherBlocksRule`、`brokenLauncherIsFoundThroughSeveralLinks`、`versionWithoutExecutePermissionIsIncomplete` |
| Codex H4 间接共用 | 版本目录和 `bundles` 里的每个链接都解析到底，再统计引用；解析不了就整条阻断 | `aliasThroughAnotherDirectoryIsCounted`、`linkInsideBundlesIsCounted` |
| Codex H5 异常启动文件 | 分成不存在、正常、异常三种，只有明确不存在才算没下载完的残留 | `oddHiddenVersionIsNotLeftover` |
| Codex H6 多入口同日版本 | 以最旧的入口版本为准，不比它旧的全部保留，入口之间的版本也就一起保留了 | `everyLauncherCountsWhenComparingDates` |
| Codex H7 内部链接加 `..` | 采用较保守的做法：链接目标里 `..` 只能出现在开头，否则按指向外部处理 | `linksMayOnlyStayInside` |
| Codex H8、Neon H1 Gradle 识别 | 只认官方标准写法，重复、续行、自定义发行包、rc 版、超过 64 KB 都算看不懂，两条 Gradle 规则一起阻断。隐藏目录和 `build` 也会查，只跳过 `.git` 和 `node_modules` | `rejectsUnclearWrapper`、`everyProjectCounts`、`unusualDistributionBlocksRule`、`oversizedOrLinkedPropertiesBlockRule` |
| Codex H9、Neon H2 更新包 | 只认 `.zip`、`.dmg`、`.pkg` 文件，其他列为跳过；三条规则都补上 `ShipIt` 检查。没有按 Neon 的备选建议放到第 4 档，因为用户要求由自己决定 | `updateFoldersAcceptOnlyPackages` |
| Codex H10 `agy-old` | 所有规则统一增加检查：启动入口指向的东西一律保留。入口读不全时这条规则阻断 | `oldAgyUsedByLauncherIsKept` |
| Codex H11、Neon M1 编译缓存 | 要先退出 Cursor 或 VS Code；变动时间相同的一起保留 | `compileCacheKeepsMostRecentTwo` |

## Medium

| 编号 | 处理 |
|---|---|
| Codex M1 配置读取 | 已修复。从主目录句柄逐级打开，核对普通文件、归属和大小 |
| Codex M2 静态检查 | 已修复。评审给出的 5 种写法全部加入自测；任何 `.write(` 都拦，只放行标准输出和标准错误 |
| Codex M3、Neon M2 第 4 档显示 0 | 已修复。没有统计到就显示原因，不显示 0 |
| Codex M4 跨对象硬链接 | 已修复。同一候选项共用一份硬链接记录；`check-sizes.sh` 也改成一次传入全部路径 |
| Codex M5 回应与代码不符 | 已更正上一轮回应 |
| Neon M3 子项消失误报成“不存在” | 已修复。打开根目录和筛选分开处理；一个账号读不了不影响其他账号 |
| Neon M4 `agy.old` | 已修复，中间必须有内容 |

## 验证

- 116 个测试通过，没有编译警告。
- 真实主目录只读扫描，58 项与 `du` 一致，不一致 0 项。
- 本机当前用户的进程，归属、路径、参数、当前目录全部读得到，改严之后没有出现“占用未知”。

## 已知限制

第一轮列出的三条仍然有效，另外补充：

- 通过链接路径启动的脚本，参数里的路径和候选项写法不同时识别不到。
- 引用检查只覆盖启动目录、版本目录和 `bundles`。其他位置直接指向某个旧版本的链接查不到；这类旧版本进废纸篓，可以找回。
