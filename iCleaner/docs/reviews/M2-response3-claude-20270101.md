# M2 第三轮评审回应（主开发 Claude）

日期：2027-01-01　对应：[Codex 第三轮](./M2-review3-codex-20270101.md)、[Neon 第三轮](./M2-review3-neon-20270101.md)，评审对象为提交 `3391e9b`

两方都没有提 Critical。Codex 提了 9 项 High、4 项 Medium，结论是暂不通过；Neon 没有 High，提了 4 项 Medium，结论是通过。核对代码后，9 项 High 全部成立，已全部修复。测试从 116 个增加到 134 个。

## High

| 编号 | 处理 | 测试 |
|---|---|---|
| H1 入口读不全时第 1 档仍放行 | 检查移到所有规则共用的位置，第 1 到 3 档都阻断，第 4 档照常统计 | `unreadableLaunchersBlockEveryTier`（三档都测了扫描和复核） |
| H2 占用漏判 | 新增 `ProcessFootprint`。不再逐一解析选项写法：参数里只要提到候选项的完整路径、相对当前目录的路径或相对主目录的路径，就算占用。pip 识别 `-Impip`、`pip.__main__` 等写法。相对主目录的比对也覆盖了“启动后换过目录”的一部分情况 | `pathsInsideOptionsCountAsRunning`、`longerNameIsNotTheSamePath`、`toolSignatures` |
| H3 任意执行位 | 改为用 `faccessat` 询问系统当前用户能不能执行，入口和各版本共用 | `programOnlyOthersMayRunIsIncomplete` |
| H4 引用漏计 | 新增 `LinkTrace`，按系统查找路径的方式逐级走，记录经过的每一处。引用统计改为查遍整个版本目录，包括各版本内部，Claude、Cursor、Grok 共用。`bundles` 用磁盘上的实际名称进入 | `launcherPassingThroughOldBundleIsCounted`、`linkInsideKeptBundleIsCounted`、`linkInsideOwnBundleIsNotShared`、`bundlesDirectoryIsFoundDespiteCase`、`aliasInsideVersionsIsCounted` |
| H5 宽松比较用于放行 | 改为严格证明：`..` 只能在开头，退回的层数不能超出候选项，绝对路径要求写法完全一致。已写进 AGENTS.md：拦截用宽松写法，放行用严格写法 | `linkToLookalikeDirectoryIsBlocked`、`linksMayOnlyStayInside`、`absoluteLinkInsideIsAllowed` |
| H6 Gradle 识别 | 文件名按不区分大小写匹配；转义的键、查询串、片段、值里的其他转义都算看不懂。标准的 `https\://` 仍支持。配置文件本身是链接时也算看不懂 | `wrapperNameIgnoresCase`、`rejectsUnclearWrapper`、`linkedPropertiesBlockRule` |
| H7 没有项目时公共缓存仍可清 | 两条规则用同一个条件：索引不完整或没有找到项目就阻断 | `unknownUsageBlocksRule` |
| H8 名称校验 | 日期必须真实存在，且是 `2026.10.16` 这种补零写法；Gradle 发行包名称保留空字段逐段核对 | `rejectsBadDated`、`impossibleDateIsNotLeftover`、`oddDistributionDirectoryIsLeftOut` |
| H9 配置重复键 | 比较原文和解析结果的字段数量，不一致就说明有重复，整份配置无效；转义写法的重复键也能发现。数值不接受 `true` 和小数 | `rejectsLooseningAndUnknown`、`invalidConfigStopsCleaning` |

## Medium

| 编号 | 处理 |
|---|---|
| Codex M1 空目录、空首参数 | 当前目录为空或不是绝对路径时按未知处理。空首参数没有改：它只会让参数列表多出一条环境变量，真正的参数不会少，结果是多拦；内容仍不显示、不记录。已在代码里注明 |
| Codex M2 静态检查 | 已修复。评审给出的 4 种写法都加入自测；`Process` 出现就拦；标准输出只抵消那一次调用，同一行的其他写入照样拦 |
| Codex M3 只按文件名识别 | 已修复。没有真实样本的 3 条规则，界面注明“按文件名认出的安装包，没有核对过内容”；当前用户不能启动的 `agy.*.old` 列为跳过 |
| Codex M4 完整读取 | 已修复。读完核对长度，并确认读取期间文件没有变化，对不上就算失败。分段返回没有做注入测试：只要读到的长度和文件大小不同就会失败，不依赖重试逻辑。另补了链接和时间相同的测试 |
| Neon M1 界面 | 已修复。三档分开小计，直接删除和废纸篓用不同图标和颜色；显示扫描时间；跳过的项不再写“预计释放”；最近变动显示到分钟，两天内的加上“几小时前”；折叠时显示跳过项数，以及退出应用后约可释放多少。按变动时间保留的两份编译缓存不遍历内容，所以不显示时间 |
| Neon M2 文档不一致 | 4 处都已补齐，包括 7 条 `shipit-*` 的规则 ID 和目录 |
| Neon M3 `bundles` 大小写、`try?` 吞错、测试名 | 已修复。公共缓存类型不对或读不了时列为跳过；测试拆成超长和链接两个 |
| Neon M4 取消重扫、错误文案 | 已修复。停止重扫会回到上一次结果；错误改为中文说明，不显示原始错误和路径；扫描开始前先检查是否已取消 |

## 验证

- 134 个测试通过，没有编译警告。大部分新测试先确认候选项原本可清理，再加入反例，检查扫描和 `recheck` 都拦下。
- 真实主目录只读扫描，58 项与 `du` 一致，不一致 0 项。除只看大小的项目有自然增长外，结果与修改前相同，没有因为改严而误拦。

## 已知限制

前两轮列出的仍然有效，变化和补充如下：

- 引用检查现在覆盖启动目录和整个版本目录。其他位置直接指向某个旧版本的链接仍查不到；这类旧版本进废纸篓，可以找回。
- 进程以相对路径启动后又换了目录，而且原来的目录既不是主目录也不是现在的目录时，识别不到。
- Gradle 用普通文件名之外的方式指定版本（例如直接用 `-g` 指到别处、系统里单独安装的 Gradle）时查不到。
