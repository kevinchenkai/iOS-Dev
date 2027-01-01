# iCleaner M2 评审（Neon）

> 2027-01-01 · gemini-4-neon-high · 评审对象：提交 `32c04d5`。原文照录，只把本机路径改成了相对链接。

以下评审仅基于本次提供的源码、脚本、方案第 2 版及部分测试文件（[FakeHome.swift](../../Tests/CleanCoreTests/FakeHome.swift)、[TreeInspectorTests.swift](../../Tests/CleanCoreTests/TreeInspectorTests.swift) 与测试名清单），未执行任何命令或读取未提供的文件。

---

## Critical

无。已核对本次提供的全部 `Sources/` 代码，确认为纯只读实现，无文件修改/删除或外部命令调用；路径逐级句柄打开（`openat` + `O_NOFOLLOW` + 同卷校验）与禁区/保留名单前置策略整体正确。

---

## High

### H1：`DirectoryHandle.entryNames()` 对变长 `dirent` 按定长拷贝 `d_name`，存在堆缓冲区越界读
- **性质**：已从代码确认
- **位置**：[DirectoryHandle.swift](../../Sources/CleanCore/DirectoryHandle.swift) — `DirectoryHandle.entryNames()`
- **触发条件与影响**：Darwin 上 `readdir()` 返回指向其内部目录缓冲区的变长 `struct dirent`（每条记录实际仅占 `d_reclen` 字节，远小于 `sizeof(struct dirent)`）。代码中 `withUnsafeBytes(of: entry.pointee.d_name)` 会把 1024 字节的 `d_name` 定长元组整体按值拷贝到栈上；当条目位于 `readdir` 内部缓冲区末尾（剩余不足 1048 字节）且紧邻未映射页或 guard page 时，会越界读取最多约 1 KB，触发 `EXC_BAD_ACCESS`（`SIGSEGV`）。常规堆布局下单元测试不易暴露，但 M3 将直接复用 `entryNames()` 做复核与空目录枚举，执行中途崩溃会造成半清理状态。
- **最小修改建议**：通过指针偏移按 `d_namlen` 精确切片，不再对 `entry.pointee.d_name` 做值拷贝：
  ```swift
  guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) else {
      throw FileSystemError.unreadableName(path)
  }
  let nameLength = Int(entry.pointee.d_namlen)
  guard nameLength <= Int(entry.pointee.d_reclen) - nameOffset else {
      throw FileSystemError.unreadableName(path)
  }
  let namePtr = UnsafeRawPointer(entry).advanced(by: nameOffset)
  let name = String(validating: UnsafeRawBufferPointer(start: namePtr, count: nameLength), as: UTF8.self)
  ```

### H2：`LauncherIndex.init` 将目录内单条目 `ENOENT` 当成整个启动目录不存在，会静默漏扫后续启动入口
- **性质**：已从代码确认
- **位置**：[Versions.swift](../../Sources/CleanCore/Versions.swift) — `LauncherIndex.init(directories:home:)`
- **触发条件与影响**：外层 `do { ... } catch FileSystemError.notFound { continue }` 同时包裹了“打开启动目录”与“遍历目录内所有条目”。若 `~/.local/bin`（或 `/opt/homebrew/bin`）中任意一个按字典序排在前面的临时文件/链接在 `entryNames()` 与 `metadata(name)`/`readLink(name)` 之间消失，抛出 `FileSystemError.notFound` 后会**直接中止该目录剩余条目的遍历**，且 `isComplete` 保持 `true`。只要另有一个已扫到的启动入口（如另一个目录或字典序更靠前的链接）使 `current` 非空，漏扫的启动入口所指向的 Claude / cursor-agent 版本就会失去 `.currentVersion` 保护，被误判为 `.ready`（可清理），M3 会将其移入废纸篓。
- **最小修改建议**：把“解析并打开 `directory`”（此时 `notFound` 才表示目录不存在、可 `continue`）与“遍历条目”拆为两段；条目级的 `FileSystemError.notFound` 只跳过该条目（或保守置 `isComplete = false`），绝不跳出整个目录的循环。

### H3：版本/bundle 比对未按大小写与 Unicode 归一化，且 `cursor-agent` 同日版本按随机哈希比大小
- **性质**：已从代码确认
- **位置**：[CandidateSelection.swift](../../Sources/CleanCore/CandidateSelection.swift) — `claudeVersions()`、`cursorVersions()`；[Versions.swift](../../Sources/CleanCore/Versions.swift) — `ToolVersion.<`
- **触发条件与影响**：
  1. **大小写/Unicode 不一致导致共用 bundle 或当前版本误判**：本机 APFS 不区分大小写，但 `claudeVersions()` 中的 `bundleUsers` 字典键、`target[0] == version.name`、`target[1] == version.bundle` 以及 `cursorVersions()` 中的 `current.contains(name)` 均使用原始区分大小写的字符串比较（与方案 3.4 及 `LauncherIndex` 使用 `normalizedName` 的策略不一致）。若两个 Claude 版本链接分别指向 `bundles/2.1.0@ABC/...` 与 `bundles/2.1.0@abc/...`（磁盘上是同一目录），`bundleUsers` 会拆成两条计数为 1 的记录，**`sharedBundle` 保护失效**，清理旧版本时会一并移走新/当前版本正在使用的 bundle；同理，多启动入口场景下大小写差异会导致被钉住的版本漏判 `currentVersion`。
  2. **同日 cursor-agent 版本顺序误判**：`ToolVersion.dated` 将 commit hash 存入 `suffix` 并按字典序比较。若同一天发布两个版本，较新版本的随机 hash 字典序小于当前版本（如当前为 `2026.10.16-e3cb207`，新版为 `2026.10.16-1a2b3c4`），新版不满足 `version > currentVersion`，超过 24 小时后会被误判为可清理旧版本。
- **最小修改建议**：
  - `claudeVersions()` 与 `cursorVersions()` 中版本名、bundle 名、`bundles` 目录及启动目标的比较与字典/集合键统一经 `normalizedName(...)` 处理。
  - `ToolVersion.dated` 同日期时不要按随机 hash 决定先后：可单独比较日期三元组，与当前版本同日期的完整版本统一保留（视同不早于当前版本）。

### H4：进程占用检测在参数截断和读取失败时会静默漏判，可能把正在使用的缓存误判为可清理
- **性质**：参数截断与静默降级**已从代码确认**；macOS 26 上同用户 Apple 签名进程对 `KERN_PROCARGS2` 是否返回 `EPERM` 以及 `cursor-agent` 是否为脚本包装器属**推测、需验证**
- **位置**：[Processes.swift](../../Sources/CleanCore/Processes.swift) — `SystemProcessProvider.snapshot()`、`ArgumentReader.read(_:limit:)`、`ToolSignature.matches(_:now:)`；[CleanScanner.swift](../../Sources/CleanCore/CleanScanner.swift) — `Pass.processRunning(inside:)`
- **触发条件与影响**：
  1. **前 3 个参数截断导致漏判**：`ToolSignature.matches` 仅检查 `arguments.prefix(3)`（且 `ArgumentReader.read` 默认 `limit = 4`）。当工具以 `/usr/bin/env python3 -m pip install ...`、`python3 -u -m pip install ...` 或 `node --max-old-space-size=4096 --no-warnings .../npm-cli.js install` 运行时，工具标识位于 `argv[3]` 或更后，`matches` 返回 `false`，正在写入缓存的 `pip`/`npm`/`node-gyp`/`playwright` 不会被识别为占用。
  2. **`proc_pidinfo` / `KERN_PROCARGS2` 失败未按“未知”处理**：
     - 若 `proc_pidinfo` 失败（`!= size` 且非 `ESRCH`），`isOwn` 静默变为 `false`，即使随后 `proc_pidpath` 也失败，`isComplete` 仍保持 `true`；极端情况下所有进程均读取失败时仍返回 `isComplete: true`（空列表），违背方案 4.1 / 6.1“读不到按占用处理”。
     - `argumentReader.read(pid)` 在 `sysctl(KERN_PROCARGS2)` 失败时静默返回 `[]` 且不影响 `isComplete`。对于由 `node`/`python`/`ruby`/`bash` 承载的工具，丢失参数会直接导致占用识别失效。
  3. **（推测、需验证）`cursor-agent` 进程匹配**：`cursor-agent-versions` 没有配置 `tools`，完全依赖 `Pass.processRunning(inside:)` 匹配 `proc_pidpath`。如果本机 `cursor-agent` 入口是调用外部 `node`/`bash` 的脚本而非版本目录内的原生可执行文件，则 `proc_pidpath` 不在版本目录内，运行中的 `cursor-agent` 将无法被 `inUse` 拦截。
- **最小修改建议**：
  - 将 `ArgumentReader.read` 的 `limit` 放宽（如 16）并在 `ToolSignature.matches` 中扫描全部已读参数（仍在内存中匹配，不显示、不记录）。
  - 在 `snapshot()` 中至少自检当前进程 `getpid()` 能成功读到路径与参数；对 `proc_pidinfo` 非 `ESRCH`/`EPERM` 错误，以及解释器类自有进程读取 `KERN_PROCARGS2` 非 `ESRCH` 失败（或 `ENOMEM`）时将 `isComplete` 置为 `false`（先在本机验证 `KERN_PROCARGS2` 对系统自带同用户进程是否会返回 `EPERM`，避免误触发全局未知）。
  - M3 前实测本机运行 `cursor-agent` 时的 `proc_pidpath` 与 `argv`，若为外部解释器驱动，补充基于参数路径前缀的占用匹配。

---

## Medium

### M1：扫描取消存在末尾竞态（取消后仍可能产出结果）、进度回调可能乱序/串台，且 `recheck` 缺少 `@concurrent`
- **性质**：已从代码确认
- **位置**：[CleanScanner.swift](../../Sources/CleanCore/CleanScanner.swift) — `scan(rules:onProgress:)`、`recheck(_:)`；[ScanModel.swift](../../Sources/iCleaner/ScanModel.swift) — `start()`、`showProgress(_:)`
- **触发条件与影响**：
  1. **取消后仍产出结果**：用户在最后一条规则接近完成、或 `scan()` 返回切回 `@MainActor` 的间隙点击“停止”，因 `CleanScanner.scan` 循环结束后未再次调用 `try Task.checkCancellation()`，且 `ScanModel.start()` 在设置 `phase = .finished(report)` 前也未检查 `Task.isCancelled`，已取消的扫描仍会把结果显示到界面（不符合方案 6.1“取消后不产生结果”）。此外，平铺文件数较多的规则（如 `homebrew-downloads`）在 `selection.candidates.map` 中未检查取消，取消响应会延迟到整条规则结束。
  2. **进度乱序与跨扫描串台**：`onProgress` 每条规则派发一个独立的非结构化 `Task { @MainActor }`，不保证执行顺序，快速规则可能导致标题回跳；且若取消/结束后立即重新开始扫描，滞后的旧任务看到 `isScanning == true` 会覆盖新扫描的进度标题。
  3. **`recheck` 并发隔离**：`CleanScanner.recheck(_:)` 未标注 `@concurrent`（仅内部 `scan` 标注），M3 在 `@MainActor` 调用时，若启用 Swift 6.2 默认调用方隔离（`NonisolatedNonsendingByDefault`），大缓存（数万条目）的 `TreeManifest` 逐项比对会落在主线程上。
- **最小修改建议**：
  - `CleanScanner.scan` 返回前及 `Pass.scan` 遍历候选时补充 `try Task.checkCancellation()`；为 `recheck(_:)` 显式标注 `@concurrent`。
  - `ScanModel` 为每次扫描分配单调递增的 `scanID` 与步骤序号，`showProgress` 丢弃旧 `scanID` 或更小序号的回调；赋值 `phase = .finished(report)` 前检查 `try Task.checkCancellation()`。（另：`Environment.live()` 可移入 `@concurrent` 内调用，避免在主线程同步 `realpath`/`open`。）

### M2：`CleanView` 混用占用与可释放口径、隐藏规则级跳过原因与精确路径，将影响 M3 确认体验
- **性质**：已从代码确认
- **位置**：[CleanView.swift](../../Sources/iCleaner/CleanView.swift) — `ReportList`、`RuleRow`、`ItemRow`
- **触发条件与影响**：
  1. **大小口径混用**：顶部与 `RuleRow` 展示 `reclaimableBytes`（“预计可释放”），但 `ItemRow` 仅展示无标签的 `item.allocatedBytes`（占用）。存在 APFS 克隆或外部硬链接时，子项大小与父项/总计对不上（例如 `conda-pkgs` 备注说明释放量远小于占用，但界面不像 CLI 那样同时展示两个数字），与 `AGENTS.md`“两个数字不能混用”不一致。
  2. **规则级拦截原因被折叠掩盖**：当规则 `access == .readable`、但因 `inUse` / `usageUnknown` / `updateInProgress` / `currentVersionUnknown` 导致全部项被跳过时，`RuleRow` 默认折叠且右侧只显示“没有可清理的”，不展开就看不到真实跳过原因；同样，只报告目录内部若含不可读子目录，折叠态也仅显示部分占用值（甚至 `Zero KB`）而无不可读提示。
  3. **影响 M3 确认流程的可见性缺口**：精确路径目前仅放在鼠标悬停 `.help()` 中，且 `claude-cli-versions` 这类双目标项（链接 + `bundles/...`）在列表里只显示版本号名称，不悬停无法确认实际处理对象；同时 `playwright-browsers`、`puccinialin-toolchain` 虽然 `selectedByDefault == false`，目前仍被计入顶部“预计可释放”总计并与默认勾选规则共用相同绿色勾选图标和默认展开状态，M3 接入选择框时会引起口径跳变。
- **最小修改建议**：
  - `ItemRow` 明确标示口径（当 `reclaimableBytes != allocatedBytes` 时同时显示“占用 / 预计释放”），并在次要行或详情中直接展示 `item.paths.map(\.displayPath)`（尤其多目标项）。
  - `RuleRow` 在 `result.reasons` 非空（或只报告项含 `unreadable` 问题）时直接在摘要中体现原因。
  - 在列表和总计中区分 `selectedByDefault` 与“需手动勾选”的项目，为 M3 确认页做好状态衔接。

### M3：方案第 2 版与代码存在两处规则漂移
- **性质**：已从代码确认
- **位置**：[PathPolicy.swift](../../Sources/CleanCore/PathPolicy.swift) — `PathPolicy.kept`；[Rules.swift](../../Sources/CleanCore/Rules.swift) — `RuleCatalog.reportOnly`；[BlockReason.swift](../../Sources/CleanCore/BlockReason.swift) — `BlockReason.Code.notFinished`；[junk-cleaner-execution-plan-claude-20270101.md](../../docs/junk-cleaner-execution-plan-claude-20270101.md) 3.2、3.3 节
- **触发条件与影响**：
  1. 方案 3.3 规定微信保留名单在 `Caches`、`Application Support`、`Containers`、`Group Containers` 下均包含 `com.tencent.xinWeChat*` 和 `*.com.tencent.xinWeChat*`，但 `PathPolicy.kept` 在 `Caches` 与 `Application Support` 缺少 `*.com.tencent.xinWeChat*`（当前可执行规则不直接扫这两目录根目录，故未直接触发，但与方案不一致）。
  2. 方案 3.2 仅列 `electron-pending`，代码拆为 `baidu-pending` 和 `ynote-pending`（共 17 条规则）；另 `BlockReason.Code.notFinished` 已定义但 `homebrew-downloads` 直接过滤了 `*.incomplete` 未产出该原因。
- **最小修改建议**：在 `PathPolicy.kept` 为微信的 `Caches` 与 `Application Support` 补齐 `*.com.tencent.xinWeChat*`；同步更新方案 3.2 的规则 ID 说明（若保留直接过滤 `*.incomplete` 的做法，可清理未使用的 `notFinished` 或将其显式展示为跳过项）。

---

## 其他重点核查结果（无问题的部分）

- **Swift 6 并发与描述符管理**：`DirectoryHandle` 仅持有不可变 `descriptor`/`path`/`node`，方法均使用无状态 `at` 系列系统调用，`entryNames()` 独立 `openat(".")` + `fdopendir` + `defer { closedir }`，无描述符泄漏；`TreeInspector` 最大深度限制 100 层，嵌套句柄数可控；`CleanScanner.scan` 标注 `@concurrent`，扫描 I/O 不阻塞主线程。
- **系统接口（除 H1、H4 外）**：`getattrlistat` 通过 `forkattr = ATTR_CMNEXT_PRIVATESIZE` 配合 `FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED` 读取 4+8 字节非对齐独占大小、`setiopolicy_np` 关闭按需下载云端文件、`FileNode` 的 `SF_DATALESS` 与锁定标记位掩码用法正确。
- **大小计算内核**：[TreeInspector.swift](../../Sources/CleanCore/TreeInspector.swift) 中单清单内硬链接去重、外部硬链接不计入释放量、APFS 克隆按 `min(privateBytes ?? 0, allocatedBytes)` 保守估算的逻辑正确（仅展示层存在 M2 问题）。

---

## 结论

- **M2 评审结论**：**暂不通过**（依据 `AGENTS.md`：Critical 和 High 清零才进入下一个里程碑，当前存在 4 项 High）。
- **M3 开工前必须先解决的事项**：
  1. 修复 **H1**（`DirectoryHandle.entryNames()` `d_name` 越界读），避免 M3 复用核心遍历原语时触发内存崩溃。
  2. 修复 **H2**（`LauncherIndex.init` 单条目 `ENOENT` 导致同目录后续启动入口被静默跳过），并补充对应单元测试。
  3. 修复 **H3**（`CandidateSelection` 大小写/Unicode 归一化与 `cursor-agent` 同日版本比较逻辑），补充大小写共用 bundle 与同日版本的测试用例。
  4. 修复 **H4**（放宽参数读取与匹配范围、收紧进程信息读取失败时的 `isComplete` 判定，并在本机验证 `KERN_PROCARGS2` 权限行为与 `cursor-agent` 运行时的进程路径形态）。
  5. 建议在进入 M3 前一并解决 **M1**（取消末尾竞态与 `recheck` 标注 `@concurrent`）和 **M2**（统一界面大小口径并显式展示目标路径与 `selectedByDefault`），避免 M3 确认流程返工。
