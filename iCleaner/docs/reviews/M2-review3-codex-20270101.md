# iCleaner M2 第三轮安全复审（Codex）

| 第二轮 High | 结论 | 本轮复核依据 |
|---|---|---|
| H1 参数截断与归属失败 | **已关闭** | 原来的 256 个、4096 字节上限已移除。401 个参数含 20,000 字节长项、数量不足、缺终止符、归属及详情读取失败用例通过。空值边界另见 M1。 |
| H2 npm 与相对路径 | **部分关闭** | `--workspace run install`、普通相对路径、选项值与当前目录已拦截。合并选项、带前缀的相对路径等仍漏判，见 H2。 |
| H3 损坏的启动入口 | **部分关闭** | 直连和多跳断链、目录、空文件、0644 均已防护。只有其他用户有执行位时仍可被当成当前用户的有效入口，见 H3。 |
| H4 Claude 间接共用 | **部分关闭** | 上轮绕出再返回的别名及 `bundles/alias` 已拦截。仍漏掉中间依赖、嵌套引用和不同大小写的目录，见 H4。 |
| H5 隐藏安装的异常启动文件 | **已关闭** | `program(at:)` 区分缺失、有效、异常，只有缺失才按残留处理。零字节和内部软链接测试通过。隐藏目录名称另见 H8。 |
| H6 多入口同日版本 | **已关闭** | `retain` 用最旧有效入口作界限。同日、介于两个入口之间以及较新版本都保留。 |
| H7 内部链接加 `..` | **部分关闭** | 重新构造 `up → .`、`out → up/../outside` 已阻断。仍能将指向真实兄弟目录的链接算作内部链接，见 H5。 |
| H8 Gradle 识别（含 Neon H1） | **部分关闭** | 隐藏目录、build、普通重复键、续行、rc、自定义文件名和超限样例通过。仍存在错误版本、漏项目及空索引放行，见 H6、H7。 |
| H9 更新包（含 Neon H2） | **已关闭** | 三条规则均已限制普通文件及扩展名，拒绝原反例，运行 ShipIt 时阻断。另测七条 `shipit-*` 的安装器占用。扩展名能证明什么见 M3。 |
| H10 agy 启动入口 | **已关闭** | 直接入口、多跳指向旧程序、另一个入口循环使索引不完整，分别验证为保留、保留、阻断。其他规则未统一执行同一要求，见 H1。 |
| H11 编译缓存占用 | **已关闭** | Cursor 原测试和补测的 VS Code 辅助进程都能阻断旧缓存。代码对保留边界用 `>=`，同时间一起保留。 |

审查提交 `3391e9b`，基线 `27c79dc`。按[第三轮请求](./M2-request3-20270101.md)、[第二轮回应](./M2-response2-claude-20270101.md)、[四档规则](../cleaning-rules.md)和[方案](../junk-cleaner-execution-plan-claude-20270101.md)复核。下文 H、M 编号为本轮独立编号。源码路径默认相对 `Sources/CleanCore/`。

**验证方法**　原版 `./scripts/test.sh` 的静态检查和 116 个测试通过。首次运行获准的测试脚本时因目录切换失败，仓库内的 SwiftPM 构建缓存得到刷新，当次新生成的输出日志已移到临时目录。另从该提交导出临时副本，在副本中重跑原测试，并仅在副本中添加 34 个 Swift Testing 测试，合跑 150 个测试通过，未见编译警告。补测包含反例和对照，反例明确断言现有代码会返回错误状态。下文“复核放行”表示同一假环境中先断言 `.ready`，再调用 `recheck([item])`，返回空问题字典。测试使用 `FakeHome`、模拟进程和设为两天后的扫描时钟。没有启动 App，也没有扫描或清理真实主目录，也没有执行被测候选程序。未复测真实目录大小。

## Critical

无。没有发现本提交的扫描器实际删除或移动用户文件。下列 High 均会影响候选资格或让相同的错误判断通过复核。

## High

### H1　启动目录读不全时，第 1 档仍可放行入口指向的内容

**已用测试复现，复核放行。** `Versions.swift:83–111,142` 的 `LauncherIndex`，`CleanScanner.swift:177–187,196–203` 的 `ruleProblems`、`evaluate`，`CandidateSelection.swift:93–96,148–155`。

在假主目录建 `.local/bin/run → ../../.npm/_cacache/tool`，目标可执行。正常扫描时 `_cacache` 为 `.kept`。仅将启动目录设为不可读，索引明确为 `isComplete == false`，同一缓存反而变成默认直删的 `.ready`。版本规则和 agy 检查索引完整性，其余规则仅查询已收集到的目标。缺失的入口就此被当成无引用。

**最小修改**　在所有可执行档共用的 `ruleProblems` 加入索引不完整阻断，保留第 4 档统计。对第 1 档、编译缓存、Gradle 和第 3 档分别测“扫描可读，复核时不可读”，都必须返回阻断原因。

### H2　可见的工具和路径参数仍有占用漏判

**已用注入进程复现，复核放行。** `Processes.swift:202–224,227–240` 的 `ToolSignature.matches`、`isNpmBusy`，`CleanScanner.swift:232–248` 的 `processRunning`、`places`。

| 输入状态 | 错误结果 |
|---|---|
| Python 参数为 `-Impip install x` 或 `-m pip.__main__ install x` | 两种形式本机均用仅显示版本的命令验证能进入 pip。注入安装参数时，第 1 档 `pip/http-v2` 仍可清理。 |
| 当前目录为假主目录，clang 参数为 `-ILibrary/Caches/node-gyp/22.1.0/include/node` | 头文件已被编译参数引用，版本目录仍为第 1 档可清理。换成绝对路径的相同选项则被拦。 |
| 当前目录为假主目录，解释器参数为 `.local/bin/agy.a=b.old` | 文件确实存在。`places` 先按等号拆开，丢了完整相对路径，旧程序仍可选。完整绝对路径对照会被拦。 |

**最小修改**　保留原始参数整体的路径解释，另加选项值和路径列表的解释。支持常用的 `-I<路径>`、Python 组合短选项及模块入口。无法区分时阻断对应工具规则。保持已通过的 npm 长期服务及 workspace 正反例。

**推测、需验证**　进程启动后若改变工作目录，用当前目录重建启动时的相对路径也可能失准。模拟“从主目录以相对路径启动 npx 脚本，后切到项目目录”可得到 `.ready`，没有实测具体服务会这样切换。不要把当前目录还原视为确定的启动目录证据。

### H3　任意执行位被当作当前用户可执行

**已用测试复现，复核放行。** `FileNode.swift:65–66` 的 `isRunnable`，`Versions.swift:98–100,114–117` 和 `CandidateSelection.swift:148–162,306–325`。

Grok 有 1.0.1、1.0.2，启动入口指向当前用户拥有的 1.0.2。设其权限为 `0645`，实测当前用户的 `access(X_OK)` 失败，但 `permissions & 0o111 != 0` 成立，1.0.1 仍进第 2 档可清理清单。相同谓词也用于 Claude、Cursor 以及保留名额计算。

**最小修改**　对已核实的普通文件按调用者身份检查有效执行权限，例如在已打开父目录下使用 `faccessat` 并核对文件身份。拒绝、无法确认或对象变化都算无效。入口与安装完整性共用判断。不需要实际启动二进制。

### H4　只计最终落点或直属链接，仍会移走被依赖的版本

**已用测试复现，复核放行。** `Versions.swift:64–70,95–105` 的 `LinkResolution`、`LauncherIndex`，`CandidateSelection.swift:185–255,266–293` 的 `claudeVersions`、`linkReferences`、`cursorVersions`。

构造 Claude 2.1.1、2.1.2、2.1.3，当前为 2.1.3。以下独立样例中 2.1.1 与其实体都仍被列入第 2 档。

- 另一个有效启动入口指向 `versions/pinned`，后者指向 `bundles/2.1.1@abc/../2.1.3@abc/…/claude`。路径查找必须经过旧目录，最终落点却在新目录。只存首尾会遗漏必要的中间目录。
- 新包内的 `bundles/2.1.3@abc/pinned` 指向旧包内的程序，验证路径可达。`visit` 只查两层直属条目，保留包内的引用未计入。
- 磁盘实际目录叫 `Bundles`，版本链接仍写 `bundles/…`。在本机不区分大小写的卷上两种写法均可访问，但 `names.contains("bundles")` 为假，直属 `Bundles/pinned` 也漏计。

另测 Cursor 版本目录内 `pinned → 2026.09.12-def/cursor-agent`，正常入口指向更新版。旧版仍可清理。这里只有 Claude 统计版本根内的额外引用。以上引用均在约定范围内。

**最小修改**　用实际枚举到的目录名和身份进入 `bundles`。单独收集保留对象内、版本根及启动入口的依赖，记录必要中间组件。优先保守拒绝名称之后出现 `..` 的引用和无法判断的跨包依赖。内部自引用不算外部共用，Cursor 也要保护版本根里的别名。

### H5　用保留名单的宽松比较证明链接留在内部，会认错目录

**已用测试复现，复核放行。** `TreeInspector.swift:166–174` 的 `linkStaysInside`，`Versions.swift:153` 的 `isSameName`，`RelativePath.swift:39–46` 的 `normalizedName`。

在 `.npm` 下创建两个实际不同的目录 `_cacache` 和 `_ca<U+200B>cache`，后一个名称中插入零宽空格。只在后者放置 `outside`。前者内的 `alias` 指向 `../_ca<U+200B>cache/outside`。验证通过 alias 能访问文件，直接访问 `_cacache/outside` 则不存在。比较前去掉零宽字符导致错误认作内部路径，整组仍为第 1 档可清理。

**最小修改**　拦截保留项可以宽匹配，授予“内部链接”资格需严格证明。相对目标从所在目录按深度处理前置 `..`，一旦越出候选根立即拒绝，不能再靠同名分量返回。绝对目标用不跟随链接的父目录身份核对，无法确定就阻断。保留合法的子目录 `../current/bin` 对照。这里确认的是整组误放行，没有观察到扫描器删除或遍历外部实体。

### H6　Gradle 会把实际在用的 8.11 判为无人使用

**已用测试复现，复核放行。** `Versions.swift:176–205` 的 `GradleProjects.visit`、`version(in:)`，`CandidateSelection.swift:365–389` 的 `gradle(inUse:)`。

一个普通项目使用 9.1.0，另一个项目位于八层内。下列三个独立样例均使索引声称完整，`gradle-unused/8.11` 进入第 2 档。

1. 第二个项目的文件名为 `GRADLE-WRAPPER.PROPERTIES`，内容指定 8.11。已验证用标准小写路径可以读到它，代码却按原字符串精确匹配而漏掉。
2. 文件先写普通键指定 9.1.0，再用 `distribution\u0055rl` 指定 8.11。OpenJDK 17 的 `Properties.load` 实测得到后一值，扫描器只认第一行。
3. URL 的路径以 `gradle-8.11-bin.zip` 结尾，查询串为 `?ref=/gradle-9.1.0-all.zip`。Java URI 解析得到 8.11 的路径，代码却拿整行最后一个斜杠后的 9.1.0。未联网或运行 Gradle 下载。

**最小修改**　按卷语义识别 wrapper 文件名。只接受能无歧义解释的属性和 URL，转义键、重复键、查询串、片段及不支持的形式都令索引不完整，两条规则一起阻断。标准值中的 `https\://` 要保留支持。用以上三个样例同时断言索引状态及分档。

### H7　没有任何项目时，Gradle 公共缓存仍可执行

**已用测试复现，复核放行。** `CandidateSelection.swift:365–379` 的 `gradle(inUse:)`。

假主目录只有 `.gradle/caches/modules-2/x`，无 Work 项目。`gradle-unused` 会阻断，`gradle-in-use/modules-2` 仍为第 3 档 `.ready`。条件 `!inUse && used.isEmpty` 只保护了前者。`build-cache-1` 共用这一分支。加入一份无法解析的配置后，两条规则反而都能阻断。

**最小修改**　按规则文档“一个项目都没找到就整条跳过”，将条件统一为 `!projects.isComplete || used.isEmpty`。分别覆盖 Work 缺失、空目录、无 wrapper、仅有未知 wrapper。

### H8　名称校验会把非标准目录作为第 2 档残留或发行包

**已用测试复现，复核放行。** `Versions.swift:20–26` 的 `ToolVersion.dated`，`CandidateSelection.swift:271–285,358–362` 的 `cursorVersions`、`gradle`。

- 存在正常 Cursor 入口时，`.2026.99.99-dead/notes` 没有启动文件，被当作未完成安装。月份和日期无效，不能证明它是更新目录。
- Gradle 项目使用 9.1.0，8.11 缓存旁存在 `wrapper/dists/gradle--8.11--bin-/notes`。默认 `split` 丢弃空字段，这个不匹配的目录也出现在 8.11 组的两个处理路径中。

**最小修改**　校验真实公历日期及既定格式，保留同日规则。发行包分隔时保留空字段并精确核对完整名称。异常目录不加入可执行清单，测试应比对组内全部路径。

### H9　配置重复键会静默丢掉用户保留项

**已用测试复现，复核放行。** `RuleConfig.swift:26–55` 的 `init(json:rules:)`、`value` 和 `CleanScanner.swift:119–122,177–180`。

假配置如下，后一项本意是保留下载缓存。

```json
{"version":1,"keepPaths":[],"keepPaths":["~/.npm/_cacache"]}
```

本机 `JSONSerialization` 转成字典后保留前一值，配置未报错，`_cacache` 成为第 1 档可清理。反转两个字段的顺序或只保留非空数组，结果为 `.kept`。另测 `{"version":true,"minIdleHours":{"npm-cacache":true}}` 也被当成数字 1 接受。没有依照“配置写错则所有项目只看”处理。

**最小修改**　在字典丢失重复信息前拒绝同层重复键，覆盖顶层及各规则映射，按解码后的键名比较。数值字段区分布尔和整数。无法严格解释的配置统一走 `.configInvalid`，测试同时检查首次扫描与复核。

## Medium

### M1　成功返回的空工作目录与空首参数没有可靠性校验

**已用模拟输入复现，系统实际出现频率需验证。** `Processes.swift:63–77,86–104,126–129,178–191` 的 `snapshot`、`read`、`arguments(in:)`，`CleanScanner.swift:241–247` 的 `places`。

注入工作目录读取成功但值为空，快照仍完整，假 npx 相对路径被还原到文件系统根下，候选复核放行。返回 EPERM 的对照则正确阻断。另用合成参数块放入空 `argv[0]`、一个脚本参数和虚构环境哨兵。跳过连续零字节时会越过空首参，再把第一条环境记录补进参数数组。未发现其被输出或落盘，未证明常规系统进程会提供这种布局。

**最小修改**　对本用户进程检查目录非空、绝对路径及解码有效性。无法确定参数边界时按未知处理，避免靠补足数量把环境记录当作参数。继续禁止输出原始参数。

### M2　只读静态检查仍漏过文件截断、进程调用与同一行的第二次写入

**已用测试复现。** `scripts/check-readonly.sh:15–37` 的 `PATTERN`、`STANDARD`、`violations`。上轮列出的五类写法已纳入自测，本轮在临时 `Sources` 中放入下列片段，脚本仍报告通过。完整样本经 `swiftc -typecheck` 通过，没有运行其中的调用。

```swift
try handle.truncate(atOffset: 0)
let p: Process = .init()
_ = Process.run(_:arguments:terminationHandler:)
FileHandle.standardOutput.write(data); try data.write(to: fileURL)
```

**最小修改**　加入文件句柄截断方法、Process 类型及静态成员的正例。标准输出例外只允许指定 CLI 文件的单次调用，不豁免整行。上述样本分别加入脚本自测。未发现当前生产源码使用这些写法。

### M3　更新包和 agy 的名称命中仍不足以证明内容及清理代价

**已用测试复现名称匹配，真实样本含义不确定。** `Rules.swift:198–235,292–295` 的 `isUpdatePackage`、`shipIt`、`agy-old`，`CandidateSelection.swift:75–96`。

向 Gemini 更新目录放入内容为普通文本的 `backup.zip`，向启动目录放入不可执行的 `agy.notes.old`，两者都能以第 3 档复核放行。现行文档允许这些名称，未证实真实更新器会这么存放文件。原 H9、H10 的类型、占用和入口问题已经修复，不能据此保证“最多重新下载一次”或文件必然是旧程序。

**最小修改**　保留用户决定的第 3 档及默认不选。没有样本前提示“按文件名识别，内容及恢复代价未验证”，显示实际文件名。对明显无执行权限的 agy 文件标为无法确认。无需为验证格式打开文件内容。

### M4　读取上限已加，完整读取与测试覆盖仍有缺口

**已从代码确认，实际短读需验证。** `DirectoryHandle.swift:157–168` 的 `readFile` 只调用一次 `read(upToCount:)`，未核对 `st_size`、EOF 或读取期间变动。现有超限样例能拦住，但返回一个恰好语法完整的前缀时，无法证明余下没有其他设置。未在静态本地普通文件上复现短读。

**最小修改**　核对初始大小，限量读至 EOF，复核长度和文件状态，异常时阻断。给读取器注入分段返回和中途失败。`TierRuleTests.oversizedOrLinkedPropertiesBlockRule` 实际只构造超限文件，补充链接行为断言并明确已接受的项目发现边界。`compileCacheKeepsMostRecentTwo` 使用错开的时间，另需固定相同时间戳验证保留边界。

## 结论

**M2 暂不通过。** 第二轮 Codex 的 11 项 High 中，6 项已关闭、5 项部分关闭。本轮无 Critical，有 9 项 High、4 项 Medium。优先修复会影响第 1 档的入口完整性、占用、链接边界和配置解析，再处理第 2 档版本引用与 Gradle 分档。把以上反例转成“应阻断或保留”的回归断言，逐项检查 `readyItems` 和 `recheck`。这些错误在稳定的假目录和相同进程快照下即可重复，不依赖已接受的末级竞态，也不需要等到 M3 执行层才能验证。
