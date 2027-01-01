# iCleaner M2 第三轮复审（Antigravity Neon）

- **评审对象**：提交 `3391e9b`（对照上一轮提交 `27c79dc`）
- **评审日期**：2027-01-01
- **验证范围**：通读 `Sources/CleanCore/`（含上一轮未审的 `RelativePath.swift`、`PathPolicy.swift`、`AppPaths.swift`、`VolumeSpace.swift`）、`Sources/iCleaner/`、`Sources/icleaner-cli/`、`Tests/CleanCoreTests/`、`scripts/test.sh`、`scripts/check-readonly.sh`、`AGENTS.md`、`docs/cleaning-rules.md` 与执行方案；已运行 `./scripts/test.sh`（静态只读检查通过，16 个测试集共 116 个临时目录单元测试全部通过，0 编译警告）。未扫描或触碰真实主目录。
- **复审结论**：**通过**（Critical 0 项，High 0 项，Medium 4 项）。

---

## 一、第二轮问题复核结论

### 1.1 第二轮 High 复核

| 编号 | 问题概述 | 结论 | 依据（均已从代码及测试确认） |
|---|---|---|---|
| Neon H1（同 Codex H8） | `GradleProjects` 静默丢弃无法解析的版本字符串，违背“看不懂就整条跳过” | **已关闭** | [Versions.swift](../../Sources/CleanCore/Versions.swift) 中 `GradleProjects.versions` 改为 `Set<ToolVersion>`；`version(in:)` 严格校验无续行、键分隔符、单条 `distributionUrl`、三段格式 `gradle-<ver>-(bin\|all).zip` 并直接以 `ToolVersion.gradle` 解析，不符即返回 `nil` 置 `isComplete = false`，同时阻断 `gradle-unused` 与 `gradle-in-use`（`rejectsUnclearWrapper`、`unusualDistributionBlocksRule`、`unknownUsageBlocksRule` 均通过）。 |
| Neon H2（同 Codex H9） | 三个更新包规则无样本全通配 `{ _ in true }` 且漏检 `ShipIt` | **已关闭** | [Rules.swift](../../Sources/CleanCore/Rules.swift) 中 `baidu-update`、`ynote-update`、`gemini-update` 均已改为 `kinds: [.file], listsOthers: true, matching: isUpdatePackage`（排除 `.` 开头，仅匹配 `.zip`/`.dmg`/`.pkg`），并统一在 `apps` 中补上 `"ShipIt"`（`updateFoldersAcceptOnlyPackages` 通过）。 |

### 1.2 第二轮 Medium 复核

| 编号 | 问题概述 | 结论 | 依据 |
|---|---|---|---|
| Neon M1（同 Codex H11） | `cursor-code-cache` / `vscode-code-cache` 未要求退出应用，`byRecency` 同时间戳任意截断，文档未说明 | **已关闭** | [Rules.swift](../../Sources/CleanCore/Rules.swift) 已为两条规则分别加入 `apps: ["Cursor.app"]` 和 `["Visual Studio Code.app"]`；[CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift) 中 `byRecency` 改为 `entry.changed >= oldestKept` 保留并列项；[cleaning-rules.md](../cleaning-rules.md) 已同步说明（`compileCacheKeepsMostRecentTwo` 通过）。 |
| Neon M2（同 Codex M3） | 第 4 档未遍历项在界面显示“占用 0 字节” | **已关闭** | [ScanReport.swift](../../Sources/CleanCore/ScanReport.swift) 中 `ScanItem.isSizeComplete` 改为 `!manifests.isEmpty && manifests.allSatisfy(\.isComplete)`；[CleanView.swift](../../Sources/iCleaner/CleanView.swift) `RuleRow.summary` 在 `allSatisfy(\.manifests.isEmpty)` 时显示原因或“无法读取”（`unmeasuredIsNotZero` 通过）。 |
| Neon M3 | `CandidateSelector.select()` 中单条消失误报 `.notFound`，单账号无权限隐藏其他账号 | **已关闭** | [CleanScanner.swift](../../Sources/CleanCore/CleanScanner.swift) 已拆分 `openDescendant` 与 `select()` 的异常捕获，后者 `notFound` 转为 `.blocked([.changedSinceScan])`；[CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift) 中 `nested` 按账号目录独立 `catch` 并记 `.blocked(parentName, .unreadable)`（`oneUnreadableAccountDoesNotHideOthers` 通过）。 |
| Neon M4（同 Codex H10） | `agy-old` 误匹配 `agy.old` 且不检查启动入口 | **已关闭** | [Rules.swift](../../Sources/CleanCore/Rules.swift) 已加 `$0.count > "agy..old".count` 并改用 `.launcherFiles`；[CleanScanner.swift](../../Sources/CleanCore/CleanScanner.swift) `evaluate` 对所有非 `viewOnly` 规则统一拦截 `launchers.refers(to:)`（`onlyOldAgyIsListed`、`oldAgyUsedByLauncherIsKept` 通过）。 |

---

## 二、新发现问题

### Critical

无。

### High

无。

### Medium

#### M1. `CleanView.swift` 的分档汇总、状态图标、跳过项大小与变动时间展示存在误导，直接影响 M3 确认流程
- **确认级别**：已从代码确认。
- **位置**：[CleanView.swift](../../Sources/iCleaner/CleanView.swift)（`ReportList.body`、`TierHeader`、`RuleRow.summary`、`ItemRow.symbol`、`ItemRow.size`、`ItemRow.body`）。
- **触发场景与影响**：
  1. **直删与废纸篓汇总混淆**：`ReportList` 顶部将第 1 档（直接删除、无法撤销、立即释放）与第 2 档（进废纸篓、需清空才释放）相加为单一数字“默认可清理 X”，各档 `TierHeader` 无分档小计，且 `ItemRow.symbol` 对第 1 档和第 2 档的 `.ready` 项使用完全相同的绿色勾（`checkmark.circle.fill`、“可清理”）。若 M3 确认页沿用这一视觉结构，用户不易一眼分辨哪部分不可撤销。
  2. **已跳过项仍显示“预计释放”**：`ItemRow.size` 仅判断 `tier != .viewOnly` 和 `reclaimableBytes != allocatedBytes`，未判断 `item.state == .ready`。当某条目为 `.blocked`（例如正在使用、刚变动过或部分不可读）且含克隆/硬链接时，界面仍会显示“占用 X，预计释放 Y”（甚至“至少占用 X，预计释放 Y”），易让用户误以为该跳过项会被清理。
  3. **变动时间粒度不足且覆盖不全**：`ItemRow` 仅在第 3 档显示“最近变动”，且用 `time: .omitted` 只显示日期。若某更新包或 `npx` 缓存在昨晚 23:00 变动、今早 06:00 扫描（未满 24 小时），界面显示昨天日期却报“最近刚变动过”，用户难以理解原因；第 2 档中完全靠变动时间决定保留哪 2 份的 `cursor-code-cache` / `vscode-code-cache` 也看不到时间。
  4. **折叠态信息与扫描时效缺失**：当某条规则因应用运行被整条拦下（如 Cursor 运行中）时，`RuleRow.summary` 只显示“要先退出应用：Cursor.app”，不提示退出后可释放多少空间；规则内有部分 `.ready`、部分 `.blocked` 时，折叠态只显示“预计释放 X”，不提示存在跳过项；页面未显示 `report.startedAt`，M3 若隔很久再确认，用户看不出扫描结果是否已陈旧。
- **最小修改建议**：
  - 顶部汇总与各档 `TierHeader` 分开展示第 1 档（直接删除）与第 2 档（进废纸篓）的小计，并展示扫描时间；
  - `ItemRow.size` 仅在 `item.state == .ready` 时附加“预计释放”；
  - 对 48 小时内变动或被 `.changedRecently` 跳过的条目显示具体时分或相对时间（如“6 小时前”）；
  - M3 确认界面将“直接删除（不可撤销）”与“移入废纸篓”用不同图标/警示色显式隔离，并在 `RuleRow` 折叠态简短标注被拦截项数或潜在释放量。

#### M2. `docs/cleaning-rules.md` 与 `Rules.swift` / `CandidateSelection.swift` 存在 4 处细节不一致
- **确认级别**：已从代码确认。
- **位置**：[cleaning-rules.md](../cleaning-rules.md) 对比 [Rules.swift](../../Sources/CleanCore/Rules.swift) 与 [CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift)。
- **触发场景与影响**：
  1. **`gradle-in-use` 清单范围少写两项**：文档第 3 档表写“在用版本的缓存，以及 `modules-2`、`build-cache-1`”，但 `CandidateSelector.gradle(inUse: true)` 实际把在用版本的 `caches/<版本>`、`wrapper/dists/gradle-<版本>-*` 和 `daemon/<版本>` 一并作为候选（虽均会自动重新下载，但文档未写明也会清 `wrapper/dists` 和 `daemon`）。
  2. **`gradle-unused` 多项目版本保留口径偏模糊**：文档写保留“`~/Work` 里有项目在用的；比在用版本更新的”，而 `gradle(inUse: false)` 用 `used.allSatisfy({ $0 < name })`，即只保留“比**所有**在用版本都更新的”（若 `~/Work` 同时有项目用 8.11 和 9.8.2，未使用的 8.12 会被归入可清理，与同节 CLI 规则“以最旧入口为准、之间都保留”的口径不同）。该逻辑对 Gradle 合理，但文档应写明“比所有在用版本都更新的”。
  3. **`shipit-*` 未列出 7 个精确规则 ID 与路径**：文档仅写“`shipit-*`（7 个应用）| `Library/Caches/<应用标识>.ShipIt`”，未列出 `shipit-claude`、`shipit-baidu`、`shipit-github`、`shipit-vscode`、`shipit-tencent-docs`、`shipit-cursor`、`shipit-ynote` 及各自目录；用户在 `config.json` 中配置 `disabledRules` 或 `minIdleHours` 时无法仅凭规则文档获知精确 ID。
  4. **小口径差异**：`tencent-docs-user-cache` 文档写 `<账号>`，代码仅匹配纯数字账号目录（`allSatisfy(\.isNumber)`）；`cursor-code-cache` / `vscode-code-cache` 的 `note` 未写明“按目录变动时间保留最近 2 份，即使误清下次启动也会自动重建”。
- **最小修改建议**：同步补全 [cleaning-rules.md](../cleaning-rules.md) 中上述 4 处描述（含 7 个 `shipit-*` 规则 ID 与路径表），并在 `Rules.swift` 微调两条编译缓存的 `note`。

#### M3. `CandidateSelection.swift` 中 `bundles` 大小写检查不一致与 `gradle-in-use` 的 `try?` 吞错
- **确认级别**：已从代码确认。
- **位置**：[CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift)（`claudeVersions()` 第 202/232 行、`linkReferences(_:)` 第 257 行、`gradle(inUse:)` 第 374 行）与 [TierRuleTests.swift](../../Tests/CleanCoreTests/TierRuleTests.swift)（`oversizedOrLinkedPropertiesBlockRule`）。
- **触发场景与影响**：
  1. `claudeVersions()` 第 202 行用大小写不敏感的 `normalizedName(name) != "bundles"` 跳过 `bundles` 目录，但第 232 行和 `linkReferences()` 第 257 行却用大小写敏感的 `names.contains("bundles")`。在大小写不敏感的 APFS 卷上，若目录名碰巧为 `Bundles`（非小写），`openChild("bundles")` 仍可打开并匹配旧版本，但 `linkReferences` 会跳过扫描 `Bundles/` 内部的别名软链（极端情况下可能漏判 `Bundles/` 内的共用链接，且漏列未链接 bundle）。
  2. `gradle(inUse: true)` 第 374 行用 `guard let caches = try? root.openChild("caches"), let node = try? caches.metadata(shared), node.kind == .directory else { continue }`。若 `.gradle/caches/modules-2` 为符号链接或无权限，错误会被 `try?` 静默吞掉导致条目消失，而不是像其他规则那样列出 `.blocked(.unexpectedKind / .unreadable)`（与 `AGENTS.md` “不要用 `try?` 吞掉安全判断里的错误”风格不完全一致；因是保守跳过，不会导致误删）。
  3. 附注：[TierRuleTests.swift](../../Tests/CleanCoreTests/TierRuleTests.swift) 中 `oversizedOrLinkedPropertiesBlockRule` 只测试了超长文件，未测试软链接形式的 `gradle-wrapper.properties`（实际 `GradleProjects.visit` 因 `kind == .file` 会跳过软链，符合文档“通过链接引入的项目查不到”的已接受限制，但测试函数名易产生误解）。
- **最小修改建议**：
  - 将 `names.contains("bundles")` 改为 `if let bundlesName = names.first(where: { isSameName($0, "bundles") })` 并用 `bundlesName` 打开；
  - `gradle(inUse: true)` 复用已打开的 `caches` 句柄或显式处理非 `notFound` 错误为 `.blocked`；
  - 将上述测试重命名为 `oversizedPropertiesBlockRule`（或补充真实断言说明）。

#### M4. `ScanModel.swift` 重扫中途取消会丢弃已有结果，错误态直接暴露原始英文类型名
- **确认级别**：已从代码确认。
- **位置**：[ScanModel.swift](../../Sources/iCleaner/ScanModel.swift)（`start()`）与 [CleanScanner.swift](../../Sources/CleanCore/CleanScanner.swift)（`scan(rules:onProgress:)`）。
- **触发场景与影响**：
  1. 当界面处于 `.finished(oldReport)` 时用户点击“扫描”再立即点“停止”，`start()` 在捕获 `CancellationError` 后无条件置 `phase = .idle`，导致上一次扫描结果丢失，只能重新全扫。
  2. 若 `scan` 抛出 `ScanError.cloudProtectionUnavailable` 或 `FileSystemError`，`phase = .failed("\(error)")` 会直接向用户显示未本地化的 Swift 枚举字符串（极端情况下还可能把 `FileSystemError` 携带的绝对路径直接展示在界面上）。
  3. `CleanScanner.scan` 在进入 `Pass(environment:)`（执行进程快照与启动入口读取）之前未先调用 `try Task.checkCancellation()`（影响极小，仅在任务启动前已被取消时会多做一次快照）。
- **最小修改建议**：
  - `ScanModel` 保留最近一次 `lastReport`，重扫取消时回到 `.finished(lastReport)`（无历史结果再回 `.idle`），并将 `ScanError` / `FileSystemError` 映射为简明中文文案；
  - 在 `CleanScanner.scan` 开头补一行 `try Task.checkCancellation()`。

---

## 三、其余重点维度审阅记录

### 3.1 `docs/cleaning-rules.md` 四档合理性与说明文字
- **分档整体合理**：
  - 第 1 档仅保留 4 条官方下载缓存，名称过滤严格，符合“确认后直接删除”的高标准。
  - 第 2 档均进废纸篓，版本保护完整。`cursor-code-cache` / `vscode-code-cache` 虽无法由路径名判断当前版本，但已要求先退出应用、24 小时静置、保留变动时间最近 2 份及并列项，且即便误清也仅是下次启动自动重建的编译缓存，放第 2 档可接受（见 M2 建议补齐说明）。
  - 第 3 档覆盖网页缓存、更新包、`gradle-in-use`、Playwright、puccinialin、`npx-cache`、`agy-old`，默认不勾选且进废纸篓。其中 `gemini-update` 所在应用并非 Electron/Squirrel，实际更新进程是否使用 Sparkle `Autoupdate` 或 GoogleUpdater 而非 `ShipIt` 属于**推测、需验证**；鉴于该规则在第 3 档、要求退出 `Gemini.app`、24 小时静置、只认常见安装包格式且文档已明确标注“无真实样本”，当前风险受控，待出现真实样本后核对即可。
  - 第 4 档 10 条只读规则边界清晰，均准确写明了不清理原因与替代处理方式。
- **说明文字**：整体直白易懂，能看懂清了会怎样；补齐 M2 的 4 处小差异后文档与代码将完全一致。

### 3.2 `RelativePath.swift` 与上一轮未审文件审阅
- **[RelativePath.swift](../../Sources/CleanCore/RelativePath.swift)**：
  - `RelativePath` 构造阶段即拒绝空分量、`.`、`..`、`/`、`\0`，后续全程以分量传递，消除路径注入风险。
  - `normalizedName(_:)` 依次过滤 `isDefaultIgnorableCodePoint`（去除零宽连接符等隐形字符）、执行与 locale 无关的大小写折叠、再做 NFC 规范映射，能防住大小写、NFD/NFC 与零宽字符伪装。
- **[PathPolicy.swift](../../Sources/CleanCore/PathPolicy.swift)**：`overlaps(_:)` 用 `zip` 同时拦截禁区/保留项的子路径与上级目录；用户配置 `keepPaths` 走 `NamePattern(literal:)` 不把 `*` 当通配符；判断顺序严格为 `.git` → 禁区 → 内置保留名单 → 用户保留路径。
- **[AppPaths.swift](../../Sources/CleanCore/AppPaths.swift)**、**[VolumeSpace.swift](../../Sources/CleanCore/VolumeSpace.swift)**、**[CommandLineTool.swift](../../Sources/icleaner-cli/CommandLineTool.swift)**、**[MainView.swift](../../Sources/iCleaner/MainView.swift)**、**[ICleanerApp.swift](../../Sources/iCleaner/ICleanerApp.swift)**、**[MenuBarContent.swift](../../Sources/iCleaner/MenuBarContent.swift)**、**[DiskStatus.swift](../../Sources/iCleaner/DiskStatus.swift)**、**[scripts/test.sh](../../scripts/test.sh)**：均未发现安全或越权问题。
  - 注：`VolumeSpace.read` 显式调用 `removeAllCachedResourceValues()` 避免旧缓存读数，并用 `volumeAvailableCapacityKey` 与 `df` 口径对齐；`CommandLineTool` 严格只读，输出已脱敏为 `~/`。

### 3.3 Swift 6 并发、取消与系统接口用法
- **并发与取消**：`Package.swift` 启用 Swift 6 语言模式；`CleanScanner.scan`、`CleanScanner.recheck` 与 `ScanModel.scan` 均标注 `@concurrent`，保证后台执行不阻塞主线程；取消检查覆盖规则循环、目录枚举（每 1024 项）、子树遍历（每 256 项）、候选项评估及 UI 回写；`ScanModel` 通过 `scanID` + `lastStep` 正确丢弃乱序/过期进度。
- **系统接口**：
  - `DirectoryHandle` 全程采用 `O_NOFOLLOW_ANY`、`openat(..., O_NOFOLLOW | O_DIRECTORY)`、`fstat` 身份绑定、`fstatat(..., AT_SYMLINK_NOFOLLOW)`、`d_namlen` 边界校验、`getattrlistat` 读取 `ATTR_CMNEXT_PRIVATESIZE`、`readFile` 使用 `O_NOFOLLOW | O_NONBLOCK` + `fstat` 核对 `S_IFREG` 与属主并限制 64 KB；
  - `Processes.swift` 使用 `proc_listallpids`（校验未截断）、`PROC_PIDT_SHORTBSDINFO`、`proc_pidpath`、`PROC_PIDVNODEPATHINFO`、`PROC_PIDTBSDINFO`、`KERN_PROCARGS2`（校验完整参数个数与 NUL 结尾），并做自身进程自检；
  - `CloudFiles.disableAutomaticDownload()` 在扫描入口强制关闭本进程云端占位文件自动下载；
  - `scripts/check-readonly.sh` 覆盖完整（含 `.write(` 与 24 条正反例自测），实测源码 0 命中。

---

## 四、M2 结论

**通过。**

第二轮全部 High（含 Neon H1、H2）及 Neon M1–M4 均已从代码与测试确认关闭，未引入新的 Critical 或 High 问题；核心只读扫描引擎、路径与符号链接防护、进程占用检测、四档规则引擎、Swift 6 并发取消与 116 项单元测试均达到进入 M3 的质量标准。上述 4 项 Medium 建议在进入 M3 开发时一并收口（尤其是 M1 涉及 M3 确认页的直删/废纸篓视觉区分与跳过项显示）。
