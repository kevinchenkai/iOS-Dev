# iCleaner M2 第二轮评审（Neon）

> 2027-01-01 · gemini-4-neon-high · 评审对象：提交 `27c79dc`。原文照录，只把本机路径改成了相对链接。

### 一、上一轮 14 项 High 复核结论

| 来源与编号 | 问题概述 | 复核结论 | 依据（均已从所附代码确认） |
|---|---|---|---|
| Codex H1 | 进程读取失败当成没有参数 | **已关闭** | [Processes.swift](../../Sources/CleanCore/Processes.swift) 中 `SystemProcessProvider.read` 区分 `.process`/`.exited`/`.unreadable`；当前用户任一进程读不全或自检不过即 `isComplete = false`，在 [CleanScanner.swift](../../Sources/CleanCore/CleanScanner.swift) 中以 `.usageUnknown` 阻断所有可执行规则。 |
| Codex H2 | 工具识别漏判 | **已关闭** | `ToolSignature.matches` 扫描全量参数而非前 3 个；`CleanScanner.processRunning(inside:)` 同时匹配进程路径与全部参数；`isNpmBusy` 识别进程标题与紧跟 npm/npx 后的子命令。 |
| Codex H3 | 启动入口索引不完整 | **已关闭** | [Versions.swift](../../Sources/CleanCore/Versions.swift) 中 `LauncherIndex.init` 同时记录 `readLink` 字面目标与 `realpath` 解析到底的位置，比较前调用 `normalizedName`；目录打开失败（非 `ENOENT`）、枚举异常或 `realpath` 非 `ENOENT` 失败均置 `isComplete = false` 阻断规则。（边界：`normalizedName` 实现文件未附，未直接审阅。） |
| Codex H4 | 共用 bundle 的别名 | **已关闭** | [CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift) 中 `claudeVersions()` 先全量扫描目录内所有软链（含不可识别名称），分别累计 `references` 与 `aliased`，再计算 `isShared` 并以 `.sharedBundle` 阻断。 |
| Codex H5 | 断链占用保留名额 | **已关闭** | `InstalledVersion.isComplete` 检查实体文件存在且非空；`retain()` 仅以完整版本参与 `keepLatest` 排名，且要求 `current.allSatisfy(\.isComplete)`，否则以 `.currentVersionUnknown` 整条阻断。 |
| Codex H6 | 同日版本按哈希排序 | **已关闭** | `ToolVersion.dated` 仅比较年月日（不比哈希）；`ToolVersion.compare` 对预发布段按数字比较；`retain()` 对与当前同日（`.orderedSame`）及与 `oldestKept` 同日版本一律保留。 |
| Codex H7 | 子树里的链接（部分采纳） | **已关闭** | [TreeInspector.swift](../../Sources/CleanCore/TreeInspector.swift) 不跟随任何软链（`O_NOFOLLOW` / `AT_SYMLINK_NOFOLLOW`），`linkStaysInside` 拦截指向候选项外部的链接，方案 4.1 已同步。**认可部分采纳理由**：`.app`/`.framework`/npm `.bin` 天然存在内部软链，非对抗模型下放行内部软链且不跟随是合理折中。 |
| Codex H8 | 元数据与打开的目录没有绑定 | **已关闭** | [DirectoryHandle.swift](../../Sources/CleanCore/DirectoryHandle.swift) 中 `openChild(_:expecting:)` 在打开后以 `fstat` 全字段比对 `FileNode`，`TreeInspector.Walk.visit` 遍历结束调用 `verifyUnchanged()` 复核目录未增减。 |
| Codex H9 | 复核后没有保留句柄 | **已关闭（M2 部分）** | `TreeManifest` 已增加 `ancestors` 并在 `hasSameContents(as:)` 中比对；`CleanScanner.recheck` 重新读取进程、启动入口与配置；逐组持有句柄与执行期核对已明确写入方案 4.1 与 `recheck` 注释，留待 M3 验收。 |
| Codex H10 | 候选范围过宽 | **已关闭** | 原规则 `homebrew-downloads`（64 位哈希+`--` 且排除 `.incomplete`）与 `playwright-browsers`（已知浏览器名+纯数字版本）均已收窄并开启 `listsOthers: true`。（注：本轮新增的更新包规则再次出现通配过宽，列于下方新问题 H2。） |
| Neon H1 | `d_name` 越界读 | **已关闭** | `DirectoryHandle.entries()` 改为按 `d_namlen` 切片并校验 `nameOffset + length <= d_reclen`，不再拷贝定长 `d_name` 数组。 |
| Neon H2 | 单个条目消失中断整个目录 | **已关闭** | `TreeInspector.Walk.visit` 对单条 `metadata` 失败记为 `.unreadable` 后继续遍历（并由 `verifyUnchanged()` 兜底）；`LauncherIndex` 在枚举中途出错时置 `isComplete = false` 保守阻断。（注：`CandidateSelection` 中仍有同类遗留，见下方新问题 M3。） |
| Neon H3 | 归一化、同日版本 | **已关闭** | 路径/名称比较已统一走 `normalizedName`/`isSameName`，同日版本见 Codex H6。（边界：`normalizedName` 实现未附。） |
| Neon H4 | 占用检测漏判 | **已关闭** | 见 Codex H1、H2。 |

**对“部分采纳”与“不采纳”的立场**：
- **Codex H7（部分采纳）**：**认可**。M2 扫描与 M3 清理均不跟随符号链接，且已拒绝指向候选项外部的链接，放行包内相对链接符合实际生态且未破坏边界。
- **Codex M1（不采纳：启动目录先 `realpath`）**：**认可**。`LauncherIndex` 仅用于反向保护“正在被使用的版本”，不产出任何删除对象；终端执行命令时系统确实会跟随多层符号链接，不跟随反而会漏认在用版本。此外目录本身仍用 `O_NOFOLLOW_ANY` 打开，且 `realpath` 非 `ENOENT` 错误会置 `isComplete = false`。

---

### 二、新发现问题

#### Critical

无。

#### High

**H1. `GradleProjects` 与 `CandidateSelection` 配合静默丢弃无法解析的版本字符串，违背“有一个项目看不懂就整条跳过”的安全约束**
- **确认级别**：已从代码确认。
- **位置**：[Versions.swift](../../Sources/CleanCore/Versions.swift)（`GradleProjects.version(in:)`、`GradleProjects.visit(_:depth:)`）与 [CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift)（`CandidateSelector.gradle(inUse:)`）。
- **触发条件与影响**：
  1. 若 `~/Work` 中存在项目 A 使用 `gradle-9.8.2-all.zip`，同时存在项目 B 的 `gradle-wrapper.properties` 使用非标准分发名（如 `gradle-custom-2026-bin.zip`、`gradle-nightly-all.zip`、`gradle-8.11.1.0-all.zip`）：`GradleProjects.version(in:)` 只要按 `-` 切出 `>= 3` 段且首段为 `gradle` 即返回 `String(parts[1])`（非 `nil`），因此 `projects.isComplete` 仍保持 `true`；随后 `gradle(inUse:)` 执行 `projects.versions.compactMap(ToolVersion.gradle)` 将该版本静默丢弃。最终 `projects.isComplete == true` 且 `used` 非空，`gradle-unused`（**第 2 档、默认勾选**）不会触发 `currentVersionUnknown`，而是把其他版本照常标为 `.ready`。
  2. 此外，`version(in:)` 用 `line.hasPrefix("distributionUrl")` 未校验 `=`/`:` 分隔符（若前面出现以 `distributionUrl` 为前缀的其他属性键会误命中），且 `parts.count >= 3` 会将 `gradle-8.11-rc-1-all.zip` 截断为 `"8.11"` 而非识别为无法解析。
- **最小修改建议**：
  - 让 `GradleProjects.version(in:)` 严格校验键分隔符（`distributionUrl` 后为 `=` 或 `:`），要求 `parts.count == 3` 且 `["bin.zip", "all.zip"].contains(parts[2])`，并直接用 `ToolVersion.gradle` 解析返回 `ToolVersion?`；任一校验不通过即返回 `nil`，使 `isComplete = false` 整条阻断，移除下游 `compactMap`。

**H2. 新增的三个更新包规则（`baidu-update`、`ynote-update`、`gemini-update`）在无真实样本下使用全通配选择器 `{ _ in true }`，且漏检 `ShipIt` 进程**
- **确认级别**：代码逻辑及与文档不一致已从代码确认；三个目录在本机尚未出现真实样本时的实际文件结构及 `baidu-update`/`ynote-update` 退出后是否由 `ShipIt` 安装为推测、需验证。
- **位置**：[Rules.swift](../../Sources/CleanCore/Rules.swift)（`RuleCatalog.yourCall` 中的 `baidu-update`、`ynote-update`、`gemini-update`），对比 [cleaning-rules.md](../../docs/cleaning-rules.md)（“所有档都适用”第 2 条与第 3 档说明）。
- **触发条件与影响**：
  1. **通配过宽导致误判可清理**：三条规则均使用 `.children(kinds: [.file, .directory], listsOthers: false) { _ in true }`，会选中目录下所有文件与子目录——包括 `.` 开头的隐藏文件、锁文件、状态/元信息文件（如 `update-info.json`、`.plist`）及未下载完的临时文件（如 `temp-*`）。文档明确注明“名称不符合预期格式就跳过”且“更新包在本机还没出现过真实样本，第一次出现时先核对格式再清”，在未见过样本的情况下放行 `{ _ in true }` 会把非更新包状态文件直接判为 `.ready`。
  2. **漏检安装进程**：[cleaning-rules.md](../../docs/cleaning-rules.md) 明确承诺“更新包还要求安装程序 `ShipIt` 没有在运行”，但代码中仅 `shipIt(...)` 传入 `apps: [app, "ShipIt"]`，`baidu-update`、`ynote-update`、`gemini-update` 均未检查 `"ShipIt"`（`gemini-update` 也未检查 Sparkle `Autoupdate` / GoogleUpdater）。若 Electron 更新包下载后在 `pending` 静置超过 24 小时，用户退出主应用时 `ShipIt` 正在读取 `pending` 执行安装，此时主应用已退出、`minIdleHours: 24` 已满足，这几条规则不会拦截，M3 执行时将误清正在安装的更新包。
- **最小修改建议**：
  - 为 `baidu-update`、`ynote-update` 的 `apps` 补上 `"ShipIt"`，并收窄名称过滤（至少排除 `.` 开头及 `temp-` 前缀，仅匹配明确的安装包格式并设 `listsOthers: true`）；
  - 对尚未见过本机真实样本的 `gemini-update`（以及未核实格式的更新目录），在确认真实目录结构与更新进程前先放到第 4 档只看大小，或使用明确白名单并设 `listsOthers: true`，不要用 `{ _ in true }` 直接放行。

#### Medium

**M1. `cursor-code-cache` 与 `vscode-code-cache` 未检查应用是否运行，`byRecency` 仅看顶层目录时间戳且同时间戳任意截断**
- **确认级别**：已从代码确认。
- **位置**：[Rules.swift](../../Sources/CleanCore/Rules.swift)（`RuleCatalog.leftovers` 中 `cursor-code-cache`、`vscode-code-cache`）、[CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift)（`CandidateSelector.byRecency(matching:)`）、[cleaning-rules.md](../../docs/cleaning-rules.md)（第 2 档说明）。
- **触发条件与影响**：
  - 两条规则为**第 2 档（默认勾选）**，但 `apps` 为空，未要求退出 `Cursor.app` / `Visual Studio Code.app`（而 `shipit-cursor`/`shipit-vscode` 已配置这两个应用名）。
  - `byRecency` 仅按 `CachedData/<40位哈希>` 顶层目录的 `latestChange` 排序；子目录内（例如测试里的 `<hash>/chrome/x`）写入文件不会更新 `<hash>` 顶层目录的 `mtime`/`ctime`，若用户回退版本或经备份迁移，当前在用缓存可能被排在 `keepLatest` 之外且在应用运行时被默认勾选。
  - 边界处若两个目录 `latestChange` 相同（如备份恢复后），`found.sort { $0.changed > $1.changed }` 按哈希字母序任意截断，未像 `retain()` 那样保留并列项。
  - 此外 [cleaning-rules.md](../../docs/cleaning-rules.md) 第 2 档仍笼统写“确认不了当前版本就整条跳过”，未同步注明这两条规则按目录变动时间保留最近 2 份。
- **最小修改建议**：
  - 为两条规则分别加上 `apps: ["Cursor.app"]` 和 `apps: ["Visual Studio Code.app"]`；
  - `byRecency` 对与第 `keepLatest` 项时间戳相等的目录一并保留，并在 [cleaning-rules.md](../../docs/cleaning-rules.md) 中补上“按变动时间保留最近 2 份”的说明。

**M2. 第 4 档（只看大小）项因拒绝或类型不符未遍历时，界面仍显示“占用 0 字节”**
- **确认级别**：已从代码确认。
- **位置**：[CleanView.swift](../../Sources/iCleaner/CleanView.swift)（`RuleRow.summary`）与 [ScanReport.swift](../../Sources/CleanCore/ScanReport.swift)（`ScanItem.isSizeComplete`）。
- **触发条件与影响**：
  - 当第 4 档规则的根目录可读（`access == .readable`），但目标子项本身是软链（`Candidate.blocked`）、跨卷或命中 `keepPaths`（`TreeInspector` 抛出 `Rejection`）时，`item.manifests` 为空数组 `[]`。
  - `ScanItem.isSizeComplete` 定义为 `manifests.allSatisfy(\.isComplete)`，对空数组返回 `true`；`item.allocatedBytes` 返回 `0`。
  - `RuleRow.summary` 在 `.viewOnly` 分支直接拼接 `isComplete ? "占用 " : "至少占用 "` 与 `allocatedBytes`，最终显示**“占用 0 字节”**（而 `ScanReport.json()` 与 `ItemRow.size` 均专门判断了 `!item.manifests.isEmpty`），违背 `AGENTS.md` “无法读取时不显示 0”的口径，易误导用户认为目录为空。
- **最小修改建议**：
  - 将 `ScanItem.isSizeComplete` 改为 `!manifests.isEmpty && manifests.allSatisfy(\.isComplete)`；
  - 在 `RuleRow.summary` 的 `.viewOnly` 分支中，若 `result.items.allSatisfy(\.manifests.isEmpty)`，显示 `items` 的原因（如“无法读取”或 `reasons` 汇总），不显示 `0 字节`。

**M3. `CandidateSelector.select()` 期间单个子项消失或单账号目录无权限，会被误报为整条规则 `.notFound` / `.permissionDenied`**
- **确认级别**：已从代码确认。
- **位置**：[CleanScanner.swift](../../Sources/CleanCore/CleanScanner.swift)（`Pass.scan(_:)`）与 [CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift)（`children`、`nested`、`byRecency`、`claudeVersions`、`cursorVersions`、`grokVersions`、`gradle`）。
- **触发条件与影响**：
  - `Pass.scan` 将 `home.handle.openDescendant(rule.root.components)` 与 `.select()` 放在同一个 `do/catch` 中。
  - 若规则根目录本身存在，但在 `entries(root)` 之后、调用 `root.metadata(name)` 或 `readLink(name)` 之前，某个临时子项恰好被外部程序删除，抛出的 `FileSystemError.notFound` 会被 `Pass.scan` 捕获并直接返回 `RuleResult(access: .notFound)`，把存在大量内容的规则目录误报为“不存在”并折叠进“没有内容”。
  - 同理，`tencent-docs-user-cache`（`nested`）中只要其中一个账号子目录无权限，就会让整条规则直接变成 `.permissionDenied`，隐藏其他可读账号目录的结果。（该问题偏保守，不会导致误删，但会造成扫描视图与 JSON 误报。）
- **最小修改建议**：
  - 将打开 `rule.root` 与执行 `select()` 拆分捕获：`openDescendant` 抛 `notFound` 才返回 `.notFound`；`select()` 内部单个子项的 `metadata`/`readLink`/`openChild` 失败按单项 `.blocked(name, .unreadable)` 或规则级 `.blocked([.changedSinceScan])` 处理。

**M4. `agy-old` 前后缀匹配存在重叠漏洞（会误匹配 `agy.old`），且不检查启动软链**
- **确认级别**：已从代码确认。
- **位置**：[Rules.swift](../../Sources/CleanCore/Rules.swift)（`RuleCatalog.yourCall` 中的 `agy-old`）。
- **触发条件与影响**：
  - 选择器 `$0.hasPrefix("agy.") && $0.hasSuffix(".old")` 未检查长度（对比 `grokVersions` 中检查了 `name.count > prefix.count + suffix.count`），因此文件名 `"agy.old"`（前后缀共用同一个 `.`）也会匹配通过。
  - 该规则位于 `~/.local/bin` 但未校验 `launchers`；若用户手动把 `~/.local/bin/agy` 软链指向某个 `agy.<ver>.old` 回退版本且当前未运行，仍会被标为 `.ready`（因属第 3 档默认不勾选且进废纸篓，影响受控）。
- **最小修改建议**：
  - 补上 `$0.count > "agy.".count + ".old".count`（并尽量限定中间段字符）；
  - 可在匹配时排除 `launchers.targets(inside: rule.root)` 指向的文件。

---

### 三、其余重点维度检查结果与验证边界

- **并发与取消**：[CleanScanner.swift](../../Sources/CleanCore/CleanScanner.swift) 的 `scan`、`recheck` 与 [ScanModel.swift](../../Sources/iCleaner/ScanModel.swift) 的 `scan` 均已标注 `@concurrent`，取消检查覆盖规则循环、目录枚举（每 1024 项）、子树遍历（每 256 项）及 UI 落盘前；`scanID` + `lastStep` 能正确丢弃过期或乱序进度回调。未发现新并发漏洞。
- **系统接口用法**：`DirectoryHandle` 使用 `O_NOFOLLOW_ANY` / `O_NOFOLLOW` / `AT_SYMLINK_NOFOLLOW` / `fstat` 身份绑定；`privateBytes` 使用 `getattrlistat(..., FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)` 与 `forkattr = ATTR_CMNEXT_PRIVATESIZE` 符合 Darwin 约定；`CloudFiles.disableAutomaticDownload` 在扫描入口先执行并失败即中止；[check-readonly.sh](../../scripts/check-readonly.sh) 自测完备且正确处理 `grep` 退出码，所附源码中未见任何修改文件或启动外部命令的调用。
- **大小口径**：`TreeInspector` 对同候选项内硬链接在 `allocatedBytes` 中去重、在 `reclaimableBytes` 中仅当 `seen == total` 且基于 `min(privateBytes ?? 0, allocatedBytes)` 计入，符合方案 4.2；除 M2 所述第 4 档未遍历项显示“占用 0 字节”外，口径一致。
- **验证边界**：本次为纯静态只读评审，未运行编译、单元测试或真实目录扫描；未附且未审阅的文件包括 `RelativePath.swift`（含 `normalizedName` 具体实现）、`Sources/icleaner-cli/`、`Sources/iCleaner/` 其余文件、`scripts/test.sh`、其余测试文件及完整方案文档其他章节。

---

### 四、M2 结论

**暂不通过**（按 `AGENTS.md` “Critical 和 High 清零才进入下一个里程碑”的标准）。

上一轮 14 项 High 在提交 `27c79dc` 中均已扎实关闭，核心扫描引擎、进程读取、句柄遍历、并发取消与静态只读检查质量良好；但评审后新增规则中存在 **2 项 High**（H1 `GradleProjects` 静默丢弃不可解析版本、H2 三个更新包规则无样本全通配 `{ _ in true }` 且漏检 `ShipIt`）。这两项改动都很小，修复并补齐对应单测后即可通过 M2 进入 M3（4 项 Medium 建议一并顺手修掉，其中 M2 界面 0 字节和 M1 编译缓存应用检测尤为推荐同步处理）。
