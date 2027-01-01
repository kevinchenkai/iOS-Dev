# iCleaner M3 评审（Antigravity Neon）

- **评审对象**：提交 `cf222a2`（范围 `9984e9b..cf222a2`，Neon 首次评审 M3）
- **评审日期**：2027-01-01
- **验证范围**：通读 `AGENTS.md`、执行方案、M3 两轮评审说明及第一轮回应、`docs/signing.md`、`scripts/check-readonly.sh`，以及 `9984e9b..cf222a2` 涉及的全部源码与测试（`CleanExecutor.swift`、`FileChanges.swift`、`AppFolder.swift`、`AuditLog.swift`、`CleanScanner.swift`、`CandidateSelection.swift`、`DirectoryHandle.swift`、`ScanReport.swift`、`TreeInspector.swift`、`CleanModel.swift`、`ConfirmSheet.swift`、`HistoryView.swift`、`CleanView.swift`、`ScanModel.swift`、`MainView.swift`、`ICleanerApp.swift`、`CommandLineTool.swift`、`CleanExecutorTests.swift`）；在临时目录运行 `./scripts/test.sh` 验证。未扫描、演练或触碰真实主目录。
- **评审结论**：**暂不通过**（Critical 0 项，High 1 项，Medium 5 项）。当前**暂不建议打开 `CleanExecutor.isReleasedForRealHome`**；修复唯一的 High（`lockFile` 并发首次创建竞态，改动很小）并确认 `./scripts/test.sh` 连续稳定通过后，即可打开开关进入方案 6.2 第 2 步由用户真实验收（建议同步带修 M1 的权限引导与按钮文案，便于真实验收）。

---

## 一、核心问题结论

1. **还有没有 Critical 或 High？**
   - **Critical：无**。`isReleasedForRealHome` 保持关闭，静态检查 `check-readonly.sh` 通过，未发现越权删除、覆盖用户内容或绕过禁区/保留名单的问题。
   - **High：1 项（H1，已用测试复现）**。`FileChanges.swift` 中 `lockFile` 使用 `openat(..., O_CREAT | O_EXLOCK)` 并发首次创建锁文件时偶发返回 `ENOENT`，导致 `./scripts/test.sh` 的 `KeepPathTests.concurrentChangesAreAllKept()` 实际失败（6 次运行失败 4 次）。
2. **能不能打开真实主目录开关？**
   - **暂不能**（按 `AGENTS.md` 门禁，须 `test.sh` 稳定通过且 High 清零）。H1 修复范围极小（拆为 `openat` + `flock`），修完复测通过即可放行。

---

## 二、分级评审意见

### Critical

无。

### High

#### H1. `DirectoryHandle.lockFile(_:waits:)` 使用 `openat(..., O_CREAT | O_EXLOCK)` 并发首次创建锁文件时随机返回 `ENOENT`，导致 `test.sh` 失败及并发加锁失准
- **确认级别**：**已用测试复现**（运行完整 `./scripts/test.sh` 时 `KeepPathTests.concurrentChangesAreAllKept()` 报错 `Caught error: .notFound(".../Library/Application Support/iCleaner/config.lock")`；随后连续 5 次运行 `./scripts/test.sh --filter concurrentChangesAreAllKept`，复现失败 3 次、通过 2 次，总计 6 次运行失败 4 次）。
- **位置**：[FileChanges.swift](../../Sources/CleanCore/FileChanges.swift)（`DirectoryHandle.lockFile(_:waits:)`，第 167–176 行），影响 [AppFolder.swift](../../Sources/CleanCore/AppFolder.swift) 的 `lock()`（`execution.lock`）和 `changeKeepPaths(...)`（`config.lock`）。
- **触发场景与影响**：
  1. 锁文件尚不存在、多个并发任务同时调用 `openat(descriptor, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | ..., 0o600)` 时，Darwin/XNU 内核在 `O_CREAT` 与 `O_EXLOCK` 组合路径上存在并发竞态，部分调用直接返回 `ENOENT`（被映射为 `FileSystemError.notFound`）。
  2. 不仅导致仓库门禁 `./scripts/test.sh` 频繁失败，在真实使用时也会导致：① 并发保存“始终保留”配置时报错“配置文件写不进去”；② 首次并发发起两批任务且 `execution.lock` 尚未创建时，后到达的一方可能误报 `StartError.logUnavailable`（“清理记录写不进去”）而非 `StartError.alreadyRunning`。
- **最小修改建议**：
  - 将创建/打开文件与加锁拆成两步：先用 `openat(descriptor, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)` 打开（仍保持不跟随链接与 `0600` 权限，对目录也会直接报错），再用 `flock(fd, LOCK_EX | (waits ? 0 : LOCK_NB))` 加锁（遇 `EINTR` 重试，遇 `EWOULDBLOCK` 关闭 `fd` 返回 `nil`，其他错误关闭 `fd` 抛出 `FileSystemError.current(path)`）。修复后连续跑多次 `concurrentChangesAreAllKept` 验证 100% 稳定。

---

### Medium

#### M1. 缺少“完全磁盘访问权限”时，界面缺乏操作指引且 `ConfirmSheet` 按钮文案误导
- **确认级别**：已从代码确认。
- **位置**：[CleanExecutor.swift](../../Sources/CleanCore/CleanExecutor.swift)（`planMoves` 第 197 行）、[ConfirmSheet.swift](../../Sources/iCleaner/ConfirmSheet.swift)（`confirmTitle`、`footer`）、[HistoryView.swift](../../Sources/iCleaner/HistoryView.swift)（`note(_:)` 第 98 行）。
- **触发场景与影响**：
  1. 缺“完全磁盘访问权限”时，用户点“清理…”等待整轮演练完成后，所有废纸篓项被列在“这次不会处理”下并提示“没有权限使用废纸篓，要先给 iCleaner‘完全磁盘访问权限’”，但界面没有说明打开路径（系统设置 → 隐私与安全性 → 完全磁盘访问权限）、没有直达系统设置的按钮，也未提醒授权后需退出并重新打开 iCleaner 才生效（这些步骤目前只写在 `docs/signing.md` 里）。
  2. 当全部勾选项目在演练中均被跳过（`passed(report).isEmpty`）时，`ConfirmSheet` 右下角主按钮显示 **`“没有勾选”`**（禁用），与用户刚刚勾选多条项进入演练的事实相悖，容易误解。
  3. `HistoryView` 在无权限时只显示“看不到东西现在在哪，可能没有权限”，未点明需要“完全磁盘访问权限”，也无操作指引。
- **最小修改建议**：
  - `confirmTitle` 在 `passed(report).isEmpty` 时改为“没有可清理的”；
  - 在 `ConfirmSheet`（演练因权限跳过时）与 `HistoryView`（出现 `.unknown` 时）补充一行简明步骤（“前往 系统设置 → 隐私与安全性 → 完全磁盘访问权限 开启 iCleaner，并重新打开 App”）及一键打开系统设置按钮（`x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`）。

#### M2. “放回原处”未纳入应用退出保护与全局状态管理，退出 App 或切换侧边栏会强杀任务或吞掉结果提示
- **确认级别**：已从代码确认。
- **位置**：[HistoryView.swift](../../Sources/iCleaner/HistoryView.swift)（`row(_:)` 第 90 行、`restore(_:)` 第 107–120 行）、[ICleanerApp.swift](../../Sources/iCleaner/ICleanerApp.swift)（`AppDelegate.applicationShouldTerminate(_:)` 第 37–45 行）。
- **触发场景与影响**：
  1. `HistoryView.restore(_:)` 直接在视图内启动未受管的 `Task`，而 `AppDelegate.applicationShouldTerminate` 只检查 `CleanModel.shared.isCleaning`。用户在放回多对象组（如 Claude CLI 或 Gradle）途中按 ⌘Q 或从菜单栏点“退出”时，App 会立刻返回 `.terminateNow` 终止进程（虽可通过审计日志在下次打开时继续放回、不会覆盖数据，但会造成不必要的半完成状态）。
  2. 放回进行中若用户切换到侧边栏其他页面，`HistoryView` 被销毁，`@State problem` 弹窗（包括“只放回了一部分……请自己核对”和“已经放回原处，不用再放一次。清理记录写不进去……”）会静默丢失；且放回期间按钮仅变灰无进度提示，工具栏“刷新”仍可并发触发 `load()`。
- **最小修改建议**：将 `restore` 的任务句柄与提示状态提升到 `CleanModel`（或全局 `HistoryModel`），让 `AppDelegate.applicationShouldTerminate` 同时等待清理和放回完成当前这一项再退出，并在放回中显示进度状态。

#### M3. 确认与结果面板存在口径落差、部分完成提示偏轻、未显示已删文件数及核对文本不可复制
- **确认级别**：已从代码确认。
- **位置**：[ConfirmSheet.swift](../../Sources/iCleaner/ConfirmSheet.swift)（`ItemSummary` 第 141 行、`OutcomeRow` 第 158 行、`ResultList` 第 171 行、`footer` 第 113–118 行）、[HistoryView.swift](../../Sources/iCleaner/HistoryView.swift)（`row(_:)` 第 81 行）。
- **触发场景与影响**：
  1. **大小口径不一致**：主界面 `CleanView` 展示“预计释放”（含克隆/硬链接时与“占用”不同），但 `ConfirmSheet` 的 `ItemSummary` 只写 `占用 X`，分组头与确认按钮也不显示各自总大小。
  2. **部分完成/失败提示偏轻且隐藏 `removedFiles`**：`ResultList` 只要非全部成功，标题一律写“已结束，有些项没有处理”。若直接删除出现 `.partial` 或退回失败出现 `.partial`，“有些项没有处理”易让人误以为安全跳过；且 `CleanReport.Item.removedFiles` / `CleanHistory.Entry.removedFiles` 在整个 UI 中从未展示，用户看不到 `.partial` 到底已删了多少文件。
  3. **核对路径不可复制 & 清理后未刷新空间**：`OutcomeRow` 与 `HistoryView` 的状态原因文本均未启用 `.textSelection(.enabled)`，遇到“请自己核对：路径（废纸篓里叫……）”时无法直接复制；点击“完成”后未调用 `disk.refresh()`（概览和菜单栏最长延迟 60 秒才更新），且 `.failed`（未开始）点“完成”也会触发不必要重扫。
- **最小修改建议**：
  - `ResultList` 对包含 `.partial`/`.failed` 的批次使用更明确的警示标题；`OutcomeRow` 在 `.partial` 且 `removedFiles > 0` 时附注“已删 N 个文件”，并为错误/核对说明加 `.textSelection(.enabled)`；
  - `ItemSummary` 在 `reclaimableBytes != allocatedBytes` 时同步标注预计释放；
  - “完成”按钮仅在 `case .done` 时执行 `disk.refresh()` 与 `scan.start()`。

#### M4. `HistoryView` 的部分放回提示与恢复后图标存在两处小瑕疵
- **确认级别**：已从代码确认。
- **位置**：[HistoryView.swift](../../Sources/iCleaner/HistoryView.swift)（`row(_:)` 第 76 行、`note(_:)` 第 95–101 行）。
- **触发场景与影响**：
  1. 多对象组部分放回后（例如 1 个已在原处、1 个仍在废纸篓），`entry.recovery` 为 `.possible`，但 `note(_:)` 仍将 `entry.moves` 全部名称列出为“在废纸篓里叫：A、B”，容易误以为两者都还在废纸篓中。
  2. 中途退出的清理记录（`entry.outcome == nil`）后来成功放回（`entry.isRestored == true`）时，第 76 行只看 `entry.outcome?.symbol`，导致已放回的条目仍显示橙色问号图标。
- **最小修改建议**：`row` 图标优先判断 `entry.isRestored` 显示绿色勾；`note` 对 `.lost` 补充常见原因（如“废纸篓已清空或有内容已不在废纸篓里，不能放回”），对部分放回场景注明仍有部分在废纸篓里。

#### M5. `CleanExecutor` 进废纸篓存在冗余整树遍历，以及 `CleanModel` 进度乱序 / `ScanModel.setKept` 同步写盘
- **确认级别**：已从代码确认。
- **位置**：[CleanExecutor.swift](../../Sources/CleanCore/CleanExecutor.swift)（`handle` 第 110 行、`trash` 第 222 行）、[CleanModel.swift](../../Sources/iCleaner/CleanModel.swift)（`showProgress` 第 102 行）、[ScanModel.swift](../../Sources/iCleaner/ScanModel.swift)（`setKept` 第 52–58 行）。
- **触发场景与影响**：
  1. **多余的重复整树遍历**：`handle` 对 `.trash` 项先调用 `prepare(item, ...)` 对全部 `targets` 逐棵完整遍历，紧接着 `trash` 进入 `relocate` 后 `step.confirm()` 又对每个目标立即调用一次 `prepare(target.manifest, config)`，导致第 1 个目标紧挨着重复遍历两次、后续目标也白遍历一次，额外增加大目录执行耗时。
  2. **进度乱序**：`CleanModel.showProgress` 未像 `ScanModel` 那样以 `runID` + `lastStep` 过滤异步送达的进度消息，快速切换项时进度文案可能短暂倒退。
  3. **主线程同步写配置与连点漏刷**：`ScanModel.setKept` 在 `@MainActor` 同步持锁写盘，且若在扫描刚启动瞬间连点第二项保留，第二次 `start()` 因 `task != nil` 直接返回会漏掉新配置的重扫。
- **最小修改建议**：`.trash` 分支直接将 `item.manifests` 交给 `trash` 由 `relocate` 逐个 `prepare` 核对（消除重复遍历且不减弱任何安全校验）；为 `CleanModel.showProgress` 增加 `runID`/`lastStep` 过滤；将 `setKept` 改为异步写配置并取消旧扫描后重扫。

---

## 三、其余重点维度审阅记录

- **确认流程与防误点**：整体设计扎实。演练 → 确认 → 执行三步强制隔离；直接删除（红色 `xmark.bin.fill`、“直接删除，无法撤销”、红色按钮）与废纸篓（绿色 `trash.fill`、“移入废纸篓，可以放回”）在主界面和确认面板均一眼可分清；确认按钮不绑定回车键且 `.interactiveDismissDisabled()` 生效，正常操作不易误触。
- **“清理记录”四种状态可读性**：
  - **可以放回**（`.possible`）：正常情况清晰，写明了废纸篓里的名称（部分放回场景见 M4）。
  - **有内容不在了**（`.lost`）：能看懂不能放回，若补充“可能已清空废纸篓”会更直观（见 M4）。
  - **看不到**（`.unknown`）：当前只写“可能没有权限”，未指明是“完全磁盘访问权限”及如何开启（见 M1）。
  - **放回了但没记下来**（`restore` + `logFailed`）：弹窗提示“已经放回原处，不用再放一次。清理记录写不进去，这次的结果没有记下来。”非常清楚，重新加载后依据磁盘身份标为“已放回原处”且隐藏按钮，防重放机制扎实。
- **取消、连点与并发边界**：
  - 演练和执行中按“停止”语义正确：演练立即停，执行用不继承取消的 `Task` 做完当前项并写完结果与 `finish` 后停止；`CleanModel` 层面 `guard task == nil` 防连点，底层 `execution.lock` 防跨实例并发（待 H1 修复 `lockFile` 首次创建竞态）。
  - 主清理任务退出保护（`AppDelegate.applicationShouldTerminate` 等 `finishCurrentWork()`）有效；“放回原处”漏接退出保护见 M2。
- **代码质量与整体复杂度**：`CleanExecutor` / `FileChanges` / `AppFolder` / `AuditLog` 职责拆分清晰，静态检查 `check-readonly.sh` 权限矩阵严格且自测完备；除了 M5 指出的 `.trash` 重复 `prepare` 外，整体结构克制，没有明显过度设计。

---

## 四、M3 结论

**暂不通过**（当前存在 1 项已复现的 High 问题 H1，导致 `./scripts/test.sh` 不稳定失败）。

修复 H1（`lockFile` 改用 `openat` + `flock`）并验证 `./scripts/test.sh` 连续通过后，Critical 与 High 即清零，可以打开 `CleanExecutor.isReleasedForRealHome` 进入方案 6.2 第 2 步由用户先单选一项进废纸篓的低风险项目做真实验收（强烈建议同时补齐 M1 的权限引导和按钮文案）。
