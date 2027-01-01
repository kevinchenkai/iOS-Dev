# M0 执行方案评审意见（Antigravity Neon）

- **评审对象**：[junk-cleaner-execution-plan-claude-20270101.md](../junk-cleaner-execution-plan-claude-20270101.md)
- **对照参考**：[macOS_26_Junk_Cleaner_Dev_Handbook.html](../macOS_26_Junk_Cleaner_Dev_Handbook.html)
- **评审日期**：2027-01-01
- **评审性质**：只读评审（未改动方案与代码，未执行任何删除；仅对本机工具链及方案涉及的目标目录做了只读现状核查）
- **评审结论**：**暂不建议直接进入 M1/M2**。方案整体方向务实、对 Gemini 手册的关键缺陷识别准确，但在清理规则精确度、符号链接与白名单边界、直接删除范围、以及 SwiftPM 打包/自签名持久化授权方面存在 **4 项 Critical、6 项 High、5 项 Medium** 问题，需在 M0 修订并补齐规则规格表与验收标准后再启动开发。

---

## 一、五个评审重点的总体结论

| 重点问题 | 结论摘要 | 关联编号 |
|---|---|---|
| 1. 第 3 节清理规则是否会误删 / 不可重建？前置条件够不够？ | **有误删与不可自动重建风险，前置条件不够可执行**。实测发现飞书 `LarkShell/update/` 内含更新器可执行文件 `darwin-updater`；`ms-playwright` 是数 GB 浏览器发行版不能自动重建；Chrome `crx_cache` 与保留名单冲突且含 `metadata.json`；`*.ShipIt` 会误中保留名单的 `antigravity`；多条规则无精确路径且缺进程/锁/版本号判据。 | C1, C4, H1, H2, M1 |
| 2. 第 4 节安全设计（白名单、软链、复核、直删/废纸篓）有无漏洞？ | **存在结构性漏洞**。若白名单根目录放宽到 `~/Library/Application Support` 或 `~/Library/Caches` 会产生横向越权；APFS 默认大小写不敏感可能导致前缀匹配绕过；全路径解析软链与删除 Claude CLI 版本软链接自相矛盾；漏了 iCloud Dataless 保护、跨卷挂载防护、TOCTOU 与审计日志逐条落盘。 | C2, C3, H3, M2, M3 |
| 3. 不装 Xcode 用 SwiftPM 打包、自签名证书和 FDA 授权是否可行？ | **总体可行，但有 3 个高危实操坑和一个“不确定”项**。本机 macOS 26.7.5 + CLT Swift 6.3.3 与 `Testing.framework` 均就绪，但手动组装 `.app` 易踩 `Bundle.module` 路径闪退；CLI 与 `.app` 的 TCC 权限上下文隔离；**macOS 26.7.5 下非 Apple 链自签名证书覆盖更新后 TCC 是否稳定保留 FDA 不确定**，必须在 M1 实测兜底。 | H4, H6 |
| 4. 第 2 节对手册的批评是否成立？ | **5 条完全成立，1 条部分成立，另漏指手册 2 处重要缺陷**。对黑名单放行子项、只查末端软链、`.skipsPackageDescendants` 漏算（实测逻辑会导致包目录直接算成 0）、目录直接取分配大小、Caches 全选的批评全部成立；对“一律进废纸篓”的批评忽略了其安全取舍；另漏指手册 FDA 检测（`isReadableFile`）误判坑与跨卷/跨根硬链接缺陷。 | M4 |
| 5. 里程碑和验收标准缺什么？ | **缺前置规格与关键门禁**。缺项目实际落点裁决（`MacOS/app-dev/CleanSweep` 与当前 `iCleaner/` 冲突）、缺 M0 模型可用性与精确路径表、缺 M1 自签名二次重装 FDA 实测与资源加载验证、缺 M2 iCloud 零下载与边界安全测试、缺 M3 真实清理后工具回归与 `removeItem` 单点静态门禁、缺 M4 快照演进与阈值定义。 | H5, H6, M5 |

---

## 二、分级评审意见

> 编号说明：`C` = Critical（阻断进入下一里程碑），`H` = High（高风险，须清零），`M` = Medium（建议修正）。

### Critical

#### [C1] 飞书 `LarkShell/update` 包含更新器二进制，清空目录内容会破坏更新功能
- **具体场景**：本机只读核查 `/Users/kk/Library/Application Support/LarkShell/update/`，目录内存在可执行文件 `darwin-updater`（1.55 MB）。方案第 3 节将该目录划入 A 档清理且未排除可执行文件；若按目录内容清理，会直接删掉飞书更新器本身。删后飞书下次启动是否会自动重新释放 `darwin-updater`：**不确定**。
- **建议改法**：
  1. 明确禁止清空 `LarkShell/update/` 整目录，且硬排除 `darwin-updater` 等更新器二进制；
  2. 先核实该目录在有待安装更新时的实际产物文件名（如 `.zip`/`.dmg`/特定子目录），仅精确匹配已知安装包产物；在未确认产物命名结构前，先将此项从 A 档降级为 B 档只报告。

#### [C2] 白名单根目录粒度未限定 + APFS 大小写不敏感导致绕过风险
- **具体场景**：
  1. **同根横向越权**：A 档目标分布在 `~/Library/Application Support/`（如 Chrome `component_crx_cache`、飞书 `LarkShell/update`）和 `~/Library/Caches/` 下。如果代码层硬编码的“允许根目录”写成 `~/Library/Application Support` 或 `~/Library/Caches`，那么 JSON 规则只要出现空子路径、拼错路径或错误通配，就会绕过白名单直接删到其他 App 的核心数据（如 `Claude`、`Cursor`、`baidunetdisk`），而黑名单无法穷举所有用户应用数据。
  2. **大小写与 Unicode 绕过**：macOS 默认 APFS 卷为大小写不敏感且存在 Unicode NFC/NFD 差异。若白名单/黑名单/保留名单仅做大小写敏感的字符串 `hasPrefix` 校验，路径大小写变体（如 `~/library/caches/com.tencent.xinwechat`）可能绕过保留名单或禁区拦截。
- **建议改法**：
  1. 代码硬编码的白名单必须细化到**每条规则自己的受控子根**（例如 `~/Library/Caches/Homebrew`、`~/Library/Application Support/Google/Chrome/component_crx_cache`），**严禁**将 `~/Library/Application Support`、`~/Library/Caches`、`~/.local/bin` 整目录作为白名单根；
  2. 强制禁止删除白名单根本身（除非规则显式声明且目标为单文件/版本目录），并把保留名单与 C 档禁区的校验置于白名单之前（deny-first）；
  3. 路径比较统一做规范化：结合卷的 `volumeSupportsCaseSensitiveNamesKey`（不敏感卷统一 case-folded + Unicode 规范化），或对存在路径结合 `(st_dev, st_ino)` 标识比对。

#### [C3] 符号链接防护与 Claude CLI 清理规则自相矛盾，且缺少父路径 TOCTOU 与 fail-closed 约束
- **具体场景**：
  1. **规则自相矛盾**：本机实测 `~/.local/share/claude/versions/2.1.358` 本身是指向 `bundles/2.1.358@2e91923ba1d1.c6036aa7/claude.app/Contents/MacOS/claude` 的**相对符号链接**。方案第 2 节称“解析整条路径的真实位置，确认仍在规则根目录内”，第 3 节又要求“软链接与 `bundles/` 目录一起删”。若直接对目标整条路径调用 `resolvingSymlinksInPath()` 后再删，删掉的将是 `claude.app` 内部的二进制文件而不是软链接本身，还会破坏 `.app` 包结构；若照搬手册禁止删任何软链接，则该规则根本无法执行。
  2. **父路径竞态与静默失败风险**：方案仅说“执行前再校验一次”，未要求读取元数据失败时必须 **fail-closed**（直接拒绝删除，而非像手册那样 `try?` 静默放行），也未说明如何防范删除路径带尾部 `/` 触发 symlink 解引用、父目录在校验到删除窗口被替换（TOCTOU）、以及待删目录内部存在其他挂载卷（`st_dev` 变化）。
- **建议改法**：
  1. 采用**两段式校验**：先对**父目录**调用 `resolvingSymlinksInPath()` 校验其真实路径在规则受控子根内；再对**末端目标**用 `lstat` 检查——默认拒绝删除符号链接，**仅当规则显式声明 `allowUnlinkSymlink == true`**（如 Claude CLI 旧版本软链）时，允许对其执行不跟随目标的 `unlink`（不带尾斜杠），而对应的 `bundles/<ver>@<hash>` 作为独立目录条目另行校验和删除；
  2. 任何属性读取（`lstat`/`realpath`/`resourceValues`）失败一律 fail-closed 终止该项删除；
  3. 递归删除目录前校验目录下不跨越文件系统边界（`st_dev` 与受控子根一致），尽可能通过基于目录文件描述符的 `openat(..., O_NOFOLLOW | O_DIRECTORY)` + `unlinkat` 收窄 TOCTOU 窗口。

#### [C4] 第 3 节缺少精确路径规格表，且存在规则自相矛盾与高危模糊匹配
- **具体场景**：
  1. **Chrome 规则自相矛盾**：保留名单明确包含“Chrome 的应用缓存”，但 A 档又默认勾选直接删除“Chrome `crx_cache`”。实测本机对应路径位于 `~/Library/Application Support/Google/Chrome/component_crx_cache` 和 `extensions_crx_cache`，两处均含 `metadata.json` 索引。
  2. **ShipIt 通配击穿保留名单**：第 3 节写“各 `ShipIt` 暂存包”，而实测本机 `~/Library/Caches/` 下存在 `com.google.antigravity.ShipIt`；若用 `*.ShipIt` 通配且未绑定保留名单过滤，会违背“保留 antigravity”约定。
  3. **“百度网盘与有道 `pending`”无精确路径**：实测本机 `Application Support` 下存在多处 `Crashpad/pending`，而 Electron 更新器的 `pending` 目录通常位于 `~/Library/Caches/*-updater/pending`；一旦路径写错或按名模糊匹配，可能误删业务待同步/待上传目录。
  4. **`agy.*.old` 未限定根目录**：未写明仅限 `~/.local/bin/agy.*.old`。
- **建议改法**：
  1. 在 M0 补充一张**《A 档规则精确路径规格表》**，逐条写明：规则 ID、精确受控根目录（相对 `~`）、匹配模式（`childrenOnly` / 精确文件名 / 受控 glob）、排除项、前置条件、删除方式（直删 / 废纸篓）；
  2. 明确裁决 Chrome `component_crx_cache` 与 `antigravity.ShipIt` 是否服从保留名单（建议默认服从保留名单，除非用户显式单独启用）；
  3. 彻底取消任何未指明精确父路径的模糊规则名称。

---

### High

#### [H1] “直接永久删除”范围过大，纳入了无法自动重建或承担回滚职责的条目
- **具体场景**：
  1. **`ms-playwright`**：位于缓存目录但实质是 Playwright 下载的 Chromium/Firefox/WebKit 完整浏览器发行版（数百 MB 至数 GB）。删掉后依赖 Playwright 的脚本或工具不会自动重建，而是直接报错缺失可执行文件，必须人工联网运行 `playwright install` 重新下载。
  2. **`puccinialin`**：本机当前在 `~/Library/Caches` 与 `~/.cache` 下均未发现该目录，其本机实际用途与删除后是否会自动无痛重建**不确定**（若为 Python/Rust 工具链下载的便携运行时缓存，同样存在离线不可用与重下成本）。
  3. **Claude CLI / `cursor-agent` 旧版本**：若直接永久删除，一旦当前版本出现严重回归需要回滚，本地已无退路（官方未必提供旧版直链）。
- **建议改法**：
  1. 将“直接永久删除”严格收窄为 **纯可自动重建的下载/HTTP/编译中间缓存**（如 Homebrew `downloads/`、npm `_cacache`、pip、`node-gyp`）；
  2. `ms-playwright` 与 `puccinialin` 改为 **默认不勾选** 且 **移入废纸篓**（或在 UI 显式警示“需手动重新安装”）；
  3. Claude CLI / `cursor-agent` 旧版本和更新包优先走 **移入废纸篓**，待用户验证新版运行正常后再清空废纸篓。

#### [H2] 第 3 节多项前置条件缺乏可编程判据，易在更新/运行期误删
- **具体场景**：
  1. **Claude CLI 旧版本**：未定义“最新 2 个”的排序规则（按字符串字典序会把 `2.1.100` 排在 `2.1.99` 之前，按 `mtime` 易被拷贝扰乱）；未说明孤儿 `bundles/` 目录的清理逻辑——若新版本正在后台下载解压到 `bundles/` 但尚未建软链接，按“未被引用的 `bundles/`”清理会把正在更新中的新版本误删。
  2. **`cursor-agent` 旧版本**：本机实测 `~/.local/bin` 下同时有 `cursor-agent` 和 `agent` 两个软链接指向 `versions/2026.10.16-e3cb207/cursor-agent`，且 `versions/` 下存在多个以 `.` 开头的隐藏目录（如 `.2026.12.15-99da7c2`，日期比当前软链更新）以及父目录的 `.install.lock`。只说“保留当前版本”未定义如何处理 `.` 前缀暂存目录、多软链指向不一致以及 `.install.lock`。
  3. **各 `ShipIt` 暂存包**：本机实测 `com.microsoft.VSCode.ShipIt/ShipItState.plist` 在更新完成后**仍残留在磁盘上**（包含 `targetBundleURL` 与 `updateBundleURL`）。若仅以 `ShipItState.plist` 存在判断有待安装更新会永久误跳过；反之若未检查 `ShipIt` 进程运行状态、未比对 `updateBundleURL` 与目标 `.app` 的 `CFBundleVersion`、且未保留冷却时间，则可能在重启安装前误删已下载好的更新包甚至干扰正在替换中的 `.app`。
  4. **Chrome `component_crx_cache`**：前置条件仅写“没在安装更新”，但 Chrome 运行期间内存中持有 `metadata.json` 对应的组件缓存状态，运行时清空可能导致组件更新异常。
  5. **`agy.*.old`**：若刚发生自更新且旧进程或回滚脚本仍需恢复 `.old`，立即删除会破坏回滚。
- **建议改法**：
  1. **Claude CLI**：按 SemVer 解析版本号排序；保留集合 = `最新 2 个版本 ∪ 所有 ~/.local/bin/* 指向版本 ∪ 运行中进程 proc_pidpath 指向版本`；反向收集这些版本引用的 `bundles/` 目录；且对 `mtime < 24h` 的 `bundles/` 一律跳过（保护下载/解压中的更新）；
  2. **`cursor-agent`**：保留 `~/.local/bin/cursor-agent` 与 `~/.local/bin/agent` 共同指向的版本及运行中进程版本；检测 `.install.lock` 占用与 `mtime < 24h` 冷却期；对 `.` 开头隐藏目录先确认其来源后再纳入（未确认前不默认勾选）；
  3. **`ShipIt`**：仅清理 `update.*` 子目录和残留 `.zip`，不删 `ShipItState.plist`；当对应 App 或 `ShipIt` 进程在运行、或 `updateBundleURL` 指向的 `.app` 版本高于 `/Applications` 目标版本且 `mtime < 7 天` 时跳过并说明原因；
  4. **Chrome `*_crx_cache` / Gemini `Updates` / 百度与有道更新目录**：前置条件统一收紧为 **对应主应用及更新进程均未运行**，且加 `mtime` 冷却窗口（如 1 小时）。

#### [H3] 第 4 节安全设计遗漏 iCloud Dataless 保护、跨卷边界与审计日志原子落盘
- **具体场景**：
  1. **iCloud 占位文件触发下载**：方案未继承手册第 1.3 节对 `ubiquitousItemDownloadingStatusKey == .notDownloaded` / `SF_DATALESS` 的跳过规则。即便不直接扫 `~/Library/Mobile Documents`，当扫描 B 档 `Downloads`、工作区 `node_modules` 或任何同步目录时，若触碰未下载占位符仍可能触发 `bird`/`cloudd` 狂拉云端文件占满仅剩 ~40GB 的磁盘。
  2. **部分失败与崩溃时的审计断层**：若批量清理中途报错（权限不足/文件被占）或 App 异常退出，按“每次执行结束写一次日志”会丢失已删除条目的记录，事后无法核对。
- **建议改法**：
  1. 将“跳过 iCloud Dataless 文件（计 0 字节、绝不打开内容、绝不删除）”和“不跨文件系统/外接挂载卷（`st_dev` 一致）”写入第 4 节硬安全规则与 `AGENTS.md`；
  2. 审计日志采用 **JSON Lines (`.jsonl`) 逐条追加落盘**（每完成或失败一条立刻写入并 flush），记录：时间戳、规则 ID、原始路径、真实父路径、操作类型（`dryRun` / `trash` / `permanentDelete`）、废纸篓目标路径、扫描估算大小、结果状态及错误码；并设置日志文件权限 `0600` 及保留轮转策略（如保留最近 100 次或 90 天）。

#### [H4] 无 Xcode 的 SwiftPM 打包、自签名持久化 FDA 与双权限上下文存在 3 个隐蔽陷阱
- **具体场景**：
  1. **SwiftPM `Bundle.module` 路径闪退**：本机已验证 macOS 26.7.5 + CLT Swift 6.3.3 和 `/Library/Developer/CommandLineTools/Library/Developer/Frameworks/Testing.framework` 存在，纯 `swift build` / `swift test` 路线可行。但 SwiftPM 自动生成的 `Bundle.module` 查找资源包时默认找 `Bundle.main.bundleURL`（即 `.app/` 根目录），而标准 `.app` 结构把资源放在 `Contents/Resources/`。手动脚本打包后从 Finder 双击启动，极易因找不到资源包直接 `fatalError` 崩溃。
  2. **自签名证书与 FDA 持久化**：本机实测 `security find-identity -v -p codesigning` 当前为 0 个有效身份。自建代码签名证书后，若未在钥匙串中设为“代码签名始终信任”，或 `codesign` 签出的 Designated Requirement 退化为 `cdhash` 而非锚定证书主题/指纹，重新构建覆盖 `/Applications/CleanSweep.app` 后 FDA 仍会失效。此外，**在 macOS 26.7.5 上，非 Apple 信任链的自签名证书在重建覆盖安装后，TCC 是否稳定保留 FDA 而不重置：不确定**。
  3. **CLI 与 GUI 权限上下文割裂 + 非 FDA 场景 TCC 弹窗**：命令行执行 `cleansweep scan --json` 时，TCC 权限继承自宿主终端（实测当前终端 `ls ~/Library/Safari` 返回 `Operation not permitted`），而非 `CleanSweep.app` 的 FDA，可能导致 M2 命令行核对与 GUI 扫描结果不一致；另外，未授 FDA 时 A 档大概率可跑通，但 B 档访问 `Downloads` 或任何 App 的 `~/Library/Containers/`（若未来涉及）会触发系统 TCC 隐私弹窗或失败（是否已有 A 档相关应用迁移至 `Containers`：**不确定**）。
- **建议改法**：
  1. 在 `CleanCore` 中显式封装资源加载器（按 `Bundle.main.resourceURL` → `Bundle.main.bundleURL` → `Bundle.module` 顺序定位规则 JSON），并在 M1 验证双击 `.app` 启动正常读取；
  2. `scripts/test.sh` 通过 `xcode-select -p` 动态定位 CLT `Frameworks` 路径并加存在性检查，不写死硬路径，同时明确仅使用 Swift Testing（不混用 XCTest）；
  3. `scripts/install.sh` 签名后自动执行 `codesign --verify --deep --strict` 与 `codesign -d -r -` 校验，确保 Designated Requirement 绑定证书而非 `cdhash`，并在 **M1 实测“构建 v1 → 授 FDA → 修改代码构建 v2 覆盖安装 → 验证 FDA 不失效”**；
  4. 明确 `cleansweep scan --json` 仅作只读核对工具且受终端权限约束，在 JSON 输出中为每个条目显式标注 `accessStatus: readable | permissionDenied | notFound`。

#### [H5] 项目存放路径与仓库归属自相矛盾
- **具体场景**：方案第 4 节写工程位置为 `MacOS/app-dev/CleanSweep/`，第 3 节 C 档要求保护“本仓库”，第 5 节提及“按仓库归档办法登记大图母版”。但本方案文档实际位于 `/Users/kk/Work/iOS-Dev/iCleaner/docs/`，本机不存在 `/Users/kk/Work/MacOS`，且 `/Users/kk/Work/iOS-Dev/iCleaner` 当前不是 git 仓库。
- **建议改法**：在 M0（第 7 节）明确确认工程的真实绝对路径与 git 仓库位置，并将 C 档“本仓库”改为动态定位（如向上查找当前工作区 `.git` 或把用户工作区根路径列表 `~/Work` 加入保护）。

#### [H6] M1–M3 里程碑与验收标准缺少关键安全与可行性门禁
- **具体场景**：
  - **M1** 仅验收“双击能启动，测试脚本通过”，且评审列为 `—`，遗漏了整套技术选型最大风险点（自签名重装后 FDA 持久化、`.app` 内资源加载、签名校验）。
  - **M2** 验收“大小与 `du` 抽查一致”缺少误差口径和必测场景（`.app` 包、稀疏文件、硬链接、无权限目录）；缺少 iCloud 零下载、大小写绕过、JSON 越权扩大根目录拒绝、扫描中途取消响应时间测试，以及“代码中尚无真实删除”的静态检查命令。
  - **M3** 验收缺少前置条件跳过自动化测试（进程运行中/锁存在/有待装更新）、TOCTOU 拦截测试、部分失败审计日志落盘测试、以及**首次真实清理后对受影响工具（`claude`/`cursor-agent`/`agy`/`brew`/Chrome/飞书等）的功能回归验证**。
- **建议改法**：按上述缺口补齐 M1–M3 验收条目，并为 M1 增加轻量复核（至少检查打包/签名脚本与 FDA 实测结果）；M2 与 M3 明确加入静态 grep 门禁（M2 全库 0 删除调用；M3 除 `SafetyGuard` 唯一私有方法外全库 0 `removeItem`/`trashItem`/`unlink`）。

---

### Medium

#### [M1] Homebrew 缓存“整项”清理偏粗，且进程检测实现未落地
- **具体场景**：本机实测 `~/Library/Caches/Homebrew/` 除下载包外还包含 `api/`、`bootsnap/`、`linkage.json`、`tool-selection/`，删整项会导致下次运行 `brew` 重新拉取全量 API JSON（弱网/离线时体验明显变差）。另外，方案要求“不拼接执行 shell 命令”同时又要检测“没有安装任务在运行”，但未写明如何检测；若仅查 `npm`/`pip`/`brew` 进程名，容易漏掉 `python -m pip`、`node` 子进程或 IDE 唤起的安装任务。
- **建议改法**：
  1. Homebrew 缓存优先细化为只清 `downloads/`（及 `Cask/`），保留 `api/` 与 `bootsnap/`（或将 `api/` 标为可选）；
  2. 明确进程检测方案：统一使用 `NSRunningApplication`（GUI 应用）与 Darwin `libproc`（`proc_listallpids` + `proc_pidpath` + `proc_pidinfo`）或 `sysctl(KERN_PROCARGS2)`（检查命令行参数，识别 `python -m pip` 等），实现真正的零 shell 调用。

#### [M2] C 档硬编码禁区与保留名单存在遗漏和表述模糊
- **具体场景**：
  1. 第 3 节 C 档禁区未列出 `~/Library/Cookies`、`~/Library/Preferences`、`~/Library/Application Support/MobileSync/Backup`（iOS 备份）、`~/.aws` / `~/.kube`、CleanSweep 自身的 `~/Library/Application Support/CleanSweep` 目录，以及 `/`、`/Users`、`$HOME`、`~/Desktop`、`~/Documents`、`/Applications` 等关键目录本身；
  2. 保留名单写“微信、Edge、Chrome、Codex、antigravity 的应用缓存”，未映射到具体路径/Bundle ID（本机实测相关目录分散在 `com.tencent.xinWeChat`、`Microsoft Edge`、`com.microsoft.edgemac`、`com.microsoft.EdgeUpdater`、`Google/Chrome`、`Codex`、`com.openai.codex`、`com.google.antigravity`、`com.google.antigravity.ShipIt` 等多处）。
- **建议改法**：在 M0 补全 C 档精确路径集合，并为保留名单的每个应用建立明确的 `bundleIDs` + `pathPrefixes` 映射表，同时覆盖 `Caches`、`Application Support` 和 `Containers`。

#### [M3] 放开“直接删除”后，缺少单点代码隔离与高危 UI 确认约束
- **具体场景**：相比手册“全库 0 `removeItem`”的绝对护栏，本方案允许对缓存直接永久删除，风险面显著增大。方案虽写了“所有删除只经过一个入口，默认演练，界面确认后才真正执行”，但未约束确认界面必须展示什么信息，也未限制 `removeItem`/`unlink` 的代码可见性。
- **建议改法**：
  1. 将直接删除封装为 `SafetyGuard` 内唯一的 `private` 方法，并在 `scripts/test.sh` 加入静态扫描门禁（除该文件指定方法外全库零命中 `removeItem`/`unlink`/`rmdir`/`trashItem`）；
  2. UI 二次确认抽屉必须将 **“永久删除（不可恢复）”** 与 **“移入废纸篓（可恢复）”** 分组隔离展示，展开显示精确路径清单与单条大小，支持单条取消勾选；单次永久删除超过安全阈值（如 >20 GB）时增加额外二次确认。

#### [M4] 第 2 节对手册的评价总体准确，但有 1 处口径偏颇与 2 处漏审
- **具体核查结果**：
  - **完全成立（5 项）**：
    1. *黑名单放行子项*：成立。手册 `SafetyGuard` 的 `forbiddenExactOrPrefixes` 仅做 `contains(path)` 精确匹配，而 `strictSubtreeBlocks` 漏了 `Desktop`、`Documents`、`Pictures`、`Movies`、`Music`、`/Applications`、`~/Library/Cookies` 和 `~/Work`；
    2. *只检查末端软链*：成立。手册用 `standardizedFileURL`（不解析软链）+ 仅查目标本身 `isSymbolicLinkKey`，且用了 `try?` 静默忽略错误；
    3. *`.skipsPackageDescendants` 漏算*：成立且更严重——手册同时有 `guard values.isRegularFile == true`，导致 `.app`/`.bundle` 包目录在统计时直接变成 **0 字节**；
    4. *清理记录对目录直接取分配大小*：成立。手册直接取目录 URL 的 `totalFileAllocatedSizeKey`，几乎为 0；
    5. *`~/Library/Caches/*` 默认全选*：成立，与本机保留名单冲突。
  - **部分成立（1 项）**：
    - *“一律移入废纸篓”*：事实层面“不清空不释放空间”成立，但手册这是刻意的安全权衡（可撤销性优先），并非编码错误。方案改用直接删除时，必须同步把适用范围严格限定在纯可重建缓存（见 H1），否则反而引入更大风险。
  - **漏审的手册缺陷（2 项，建议顺手规避）**：
    1. 手册 `FullDiskAccessChecker` 使用 `FileManager.default.isReadableFile(atPath:)`（底层 `access(2)`）探测 Safari `Bookmarks.plist` 与 `TCC.db`，再兜底列举 `~/Library/Mail`。若用户未用过 Safari/Mail（文件不存在）或受 `access(2)` 与 TCC 行为差异影响，极易误判；应改为真正 `open(2)` 只读探测确定存在的 TCC 保护路径（如 `/Library/Application Support/com.apple.TCC/TCC.db`），严格区分 `EPERM`/`EACCES` 与 `ENOENT`；
    2. 手册 `FastDirectorySizer` 的 `seenInodes` 局限在单目录扫描内（跨规则根硬链接无法去重），且未检查 `volumeIdentifierKey` 防止跨卷遍历。

#### [M5] M0 / M4 / M5 里程碑与第 7 节确认项存在若干规划缺口
- **具体场景**：
  1. 第 5 节要求“M0 确认两个指定模型（Codex Astra-6.3、Antigravity Neon）在本机可用”，但未写入 M0 验收标准；
  2. 第 4 节工程结构包含 `AGENTS.md`（开发与评审共用安全规则），但第 6 节里程碑中未安排其编写与评审节点；
  3. M4 未定义快照文件位置、schema 版本兼容、保留数量上限、扫描中断时防止写入半成品快照的原子替换机制，也未定义“交换文件过大提示重启”的具体阈值（建议如 `swap used >= 4 GB` 或可配置）及 B 档“复制给 AI 的提示词”脱敏规范；
  4. M5 缺少素材体积 `<= 500KB` 校验、无 `actool` 下的 `@2x` 与深浅色外观验收、以及菜单栏常驻应用“关闭主窗口不退出、点击菜单栏图标能重新激活置前主窗口”的交互验收；
  5. 第 7 节“需要你确认”遗漏了工程目录落点（H5）、Chrome/`antigravity.ShipIt` 与保留名单冲突裁决（C4）、以及 `ms-playwright`/旧版 CLI 是否走废纸篓（H1）。
- **建议改法**：在 M0 修订版中同步补全上述里程碑验收条目、`AGENTS.md` 节点（建议 M1 落地、M2 随安全评审复核）以及第 7 节待确认清单。

---

## 三、建议在修订版 M0 立即补齐的产物清单

1. **《A 档规则精确路径与前置条件规格表》**（逐条固化路径、匹配模式、保留策略、进程/版本判据、直删 vs 废纸篓）；
2. **《保留名单与 C 档禁区精确映射表》**（含 Bundle ID 与目录前缀，覆盖大小写不敏感校验规则）；
3. **修订后的第 4 节安全规范**（两段式软链校验、规则级白名单子根、iCloud Dataless 与跨卷保护、JSONL 逐条审计日志、`removeItem` 单点静态门禁）；
4. **修订后的第 6–7 节**（明确项目仓库路径、补齐 M1–M5 关键验收标准与第 7 节待决问题）。
