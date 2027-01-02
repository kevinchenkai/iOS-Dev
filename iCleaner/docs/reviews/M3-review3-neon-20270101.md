# iCleaner M3 第三轮复审（Antigravity Neon）

- **评审对象**：提交 `47f1db7`（改动范围 `cf222a2..47f1db7`）
- **评审日期**：2027-01-01
- **验证范围**：通读 `AGENTS.md`、`M3-request3-20270101.md`、`M3-response2-claude-20270101.md` 及 `cf222a2..47f1db7` 全部源码、测试与脚本改动（`FileChanges.swift`、`AppFolder.swift`、`AuditLog.swift`、`CleanExecutor.swift`、`TreeInspector.swift`、`HistoryModel.swift`、`HistoryView.swift`、`ConfirmSheet.swift`、`CleanModel.swift`、`ScanModel.swift`、`ICleanerApp.swift`、`CleanExecutorTests.swift`、`check-readonly.sh`）；在临时目录连续运行 3 次完整 `./scripts/test.sh`，全部通过（静态检查通过，19 个测试集 212 个测试 3/3 轮 0 失败、0 编译警告）。未修改代码，未碰真实主目录。
- **复审结论**：**通过**（Critical 0 项，High 0 项，Medium 0 项）。待另一方（Codex）同样确认通过后，**可以打开 `CleanExecutor.isReleasedForRealHome`**，进入方案 6.2 第 2 步由用户先单选一项进废纸篓的低风险项目做真实验收。

---

## 一、第二轮问题复核结论

### 1.1 High 复核

| 编号 | 问题概述 | 结论 | 依据 |
|---|---|---|---|
| Neon H1（同 Codex R2-M2） | `lockFile` 并发首次创建锁文件偶发返回 `ENOENT` | **已关闭** | **已从代码确认并用测试验证。** 认可主开发未采纳“直接 `openat(O_CREAT)` + `flock`”而改用“先 `openat` 打开现成文件，遇 `ENOENT` 再以 `O_CREAT \| O_EXCL` 独占创建，遇 `EINTR`/`EEXIST`/`ENOENT` 在有界循环（100 次）内重试”的写法。原因成立：实测表明竞争根源在 macOS/APFS 并发 `O_CREAT` 本身而非 `O_EXLOCK`；新写法下并发首次创建时只有一方赢得 `O_CREAT \| O_EXCL` 并原位持有 `O_EXLOCK`，其余各方遇 `EEXIST` 回退到打开现成文件并正确等待（或非阻塞返回 `nil`），同时对符号链接（`O_NOFOLLOW`→`ELOOP`）、目录（`O_RDWR`→`EISDIR`）和无权限（`EACCES`/`EPERM`）立即跳出报错，目录缺失时也有界退出。本机连续 3 次运行完整 `./scripts/test.sh`（共 600 轮 × 16 并发 `lockSurvivesConcurrentCreation` 及 3 次 `concurrentChangesAreAllKept`），故障数与互斥重叠数均为 0。 |

### 1.2 Medium 复核

| 编号 | 问题概述 | 结论 | 依据（均已从代码确认） |
|---|---|---|---|
| Neon M1 | 缺少“完全磁盘访问权限”指引 & 演练全跳过时按钮写“没有勾选” | **已关闭** | [HistoryView.swift](../../Sources/iCleaner/HistoryView.swift) 新增 `TrashAccessHint`，写明“系统设置 → 隐私与安全性 → 完全磁盘访问权限”及重启要求并提供直达系统设置的 `Link`，分别在 [ConfirmSheet.swift](../../Sources/iCleaner/ConfirmSheet.swift) 演练因无权限跳过时与 `HistoryView` 出现 `.unknown` 时展示；`confirmTitle` 在 `passed(report).isEmpty` 时改为“没有可以清理的”。 |
| Neon M2 | “放回原处”缺少退出保护与全局状态管理 | **已关闭** | 新增全局 [HistoryModel.swift](../../Sources/iCleaner/HistoryModel.swift)（`@MainActor @Observable`，`HistoryModel.shared`），[ICleanerApp.swift](../../Sources/iCleaner/ICleanerApp.swift) 的 `applicationShouldTerminate` 已同时检查并等待 `CleanModel.shared.isCleaning` 与 `HistoryModel.shared.isRestoring`；`HistoryView` 放回时显示行内 `ProgressView` 并禁用工具栏“刷新”；[check-readonly.sh](../../scripts/check-readonly.sh) 已同步收紧为仅允许 `HistoryModel` 发起 `.restore`。 |
| Neon M3 | 确认/结果页口径、部分完成提示、`removedFiles`、核对文案复制与刷新空间 | **已关闭** | [ConfirmSheet.swift](../../Sources/iCleaner/ConfirmSheet.swift) 分组头新增“已勾选”预计释放合计；`ItemSummary` 在占用与预计释放不同时两者同显；`ResultList` 对 `.partial`/`.failed` 给出独立橙色警示标题；`OutcomeText` 在 `.partial && removedFiles > 0` 时显示“已删除 N 个文件”并启用 `.textSelection(.enabled)`（同时复用于 `HistoryView`）；`footer` 仅在 `.done` 时点“完成”刷新 `disk.refresh()` 与 `scan.start()`，`.failed` 仅显示“关闭”。 |
| Neon M4 | `HistoryView` 部分放回提示与已放回图标 | **已关闭** | [AuditLog.swift](../../Sources/CleanCore/AuditLog.swift) 新增 `waiting` 字段记录仍在废纸篓中的子集；[HistoryView.swift](../../Sources/iCleaner/HistoryView.swift) 的 `row` 图标优先判断 `entry.isRestored` 显示绿勾，`note` 对部分放回只列 `entry.waiting` 并注明其余已在原处，对 `.lost` 说明可能清空过废纸篓。 |
| Neon M5 | 进度乱序、同步保存配置、连点漏刷；以及 `.trash` 重复整树遍历 | **已关闭**（部分不采纳理由成立） | [CleanModel.swift](../../Sources/iCleaner/CleanModel.swift) 已补齐 `runID` + `lastStep` 过滤乱序进度；[ScanModel.swift](../../Sources/iCleaner/ScanModel.swift) 的 `setKept` 已改为串行异步 `@concurrent` 保存，并在保存后取消并等待旧扫描再重扫。**认可“重复整树遍历”不采纳理由**：第一遍整组 `prepare` 可在移动第一个对象前就拦下后续对象的异常，避免无谓移走再退回；第二遍逐项 `confirm` 保障移动每个对象前都重新核对。多花少量只读时间换取更少回滚风险，权衡合理。 |

---

## 二、新发现问题

### Critical

无。

### High

无。

### Medium

无。

---

## 三、新增并发与状态逻辑复核记录

- **`HistoryModel` 与退出保护**（已从代码确认）：
  - `putBack(_:)` 用 `guard task == nil else { return }` 防连点，执行放回后统一 `await load()` 再清空 `restoring` 与 `task`；结果提示 `problem` 保存在全局 `HistoryModel` 上，切换侧边栏再切回不会丢失，且 `load()` 成功时不会覆盖尚未关闭的 `problem`。
  - `AppDelegate.applicationShouldTerminate` 在 `isCleaning || isRestoring` 时返回 `.terminateLater`，依次等待 `CleanModel.shared.finishCurrentWork()` 与 `HistoryModel.shared.finishCurrentWork()` 后再调用 `sender.reply(toApplicationShouldTerminate: true)`，不会强杀正在进行的放回任务。
  - 若放回进行中用户切到清理页发起真实清理，底层 `execution.lock` 会以 `StartError.alreadyRunning` 拦截，不会冲突。
- **异步保存配置与配置锁**（已从代码确认）：
  - `ScanModel.setKept` 通过 `let previous = saving; saving = Task { await previous?.value ... }` 将连续点击串行化，文件读写在 `@concurrent` 的 `Self.save` 中执行，不阻塞 `@MainActor`；写完后 `task?.cancel(); await task?.value; start()` 确保最终展示的一定是基于最新配置的扫描结果。
  - 锁序检查：`CleanExecutor` 在持有 `execution.lock` 期间于单项内获取 `config.lock`，`AppFolder.changeKeepPaths` 只获取 `config.lock` 而不获取 `execution.lock`，锁依赖为单向无环，不存在死锁。
- **无需阻塞的小观察**（不构成缺陷，记录备查）：
  - `HistoryView` 在 `load()` 失败时复用了标题为“放回原处”的 `.alert`；`ConfirmSheet` 在有废纸篓项因无权限跳过时，每次勾选切换都会在视图体里重算一次 `AppEnvironment.hasTrashAccess()`（单次本地目录 `openat/close`，耗时微秒级，不影响使用）。

---

## 四、回答与结论

1. **还有没有 Critical 或 High**：**无。**
2. **能不能打开真实主目录的开关**：**可以。** `CleanExecutor.isReleasedForRealHome` 当前仍为 `false`；在 Codex 复审同样通过后，可将其打开并按方案 6.2 第 2 步由用户先单选一项进废纸篓的低风险项目做真实验收。

**结论：通过。**
