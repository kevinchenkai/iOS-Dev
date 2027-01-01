# Mac 例行清理 App 执行方案

日期：2027-01-01　产出：Claude　状态：待确认，尚未写任何 App 代码

参考：[macOS_26_Junk_Cleaner_Dev_Handbook.html](./macOS_26_Junk_Cleaner_Dev_Handbook.html)（Gemini 给的建议）。同目录的 `macOS_26_AI_Native_Dev_Handbook.html` 本次未纳入。

## 1. 目标

把过去几周对话里反复手工做的事做成一个自用的原生 App，打开即可完成一次例行清理：

1. **看现状**：剩余空间、交换文件、开机天数；交换文件过大时提示重启。
2. **A 档一键清理**：扫描可重新生成的缓存和旧版本，预览后执行。
3. **B 档只报告**：大目录列出大小和删除代价，可在 Finder 中打开，也可复制一段给负责 AI 会话的提示词。
4. **解释增长**：每次扫描存一份快照，下次直接显示“哪个目录多了多少”。

第 4 项来自实际经验：空间突然变少时（`starfighter2/.checks` 11G、`Android-Dev` 39G），找原因比删缓存花的时间多，收益也大得多。

**第一版不做**：App 卸载器、矩形树图、系统级（root）清理、定时自动删除、App 内调用大模型、上架分发。

## 2. 对 Gemini 手册的取舍

手册的总体方向可用：原生 SwiftUI、关闭沙盒、按风险分级、按实际分配块统计大小、不跟随符号链接、用临时目录做测试。

下面几处照抄会出问题（通读代码得出，未编译验证手册代码）：

| 手册做法 | 问题 | 本方案改为 |
|---|---|---|
| `SafetyGuard` 用禁区黑名单 | 没列到的路径都能删；`Desktop`、`Documents` 只拦目录本身，子项放行；`~/Work` 完全不拦 | **白名单**：只能删规则声明的根目录之下的项，黑名单作为第二道 |
| 只检查目标本身是否为符号链接 | 父目录是链接时仍可能删到外面 | 解析整条路径的真实位置，确认仍在规则根目录内；执行前再校验一次 |
| 大小统计用 `.skipsPackageDescendants` | `.app` 等包内部不被遍历，大小漏算 | 遍历包内部 |
| 清理记录里对目录直接取分配大小 | 只得到目录项本身，接近 0 | 记录扫描阶段递归算出的大小 |
| 一律移入废纸篓 | 不清空废纸篓就不释放空间 | 可重新生成的缓存：确认后直接删除；其他一律进废纸篓 |
| `~/Library/Caches/*` 默认全选 | 包含你明确要保留的应用缓存 | 逐条列出规则，不做整目录通配 |

## 3. 清理规则（来自本机实际情况）

### A 档：可执行，默认勾选

| 项目 | 规则 | 前置条件 |
|---|---|---|
| Claude CLI 旧版本 | 保留最新 2 个和当前链接指向的版本；软链接与 `bundles/` 目录一起删 | 该版本没有进程在运行 |
| cursor-agent 旧版本 | 保留当前版本 | 同上 |
| `agy.*.old` | 全部 | 同上 |
| Homebrew、npm `_cacache`、pip、`node-gyp` 缓存 | 整项 | 没有安装任务在运行 |
| `ms-playwright`、`puccinialin` | 整项 | 没有进程在用 |
| 更新包：Chrome `crx_cache`、百度网盘与有道 `pending`、Gemini `Updates` | 目录内容 | 对应应用没在安装更新 |
| 飞书 `LarkShell/update`、各 `ShipIt` 暂存包 | 仅当确认更新已装好或包已过期 | 有待安装的更新则跳过并说明 |

conda 缓存第一版只显示不清理：硬链接导致实际释放量远小于显示值。

### 保留名单（默认不扫不删）

微信、Edge、Chrome、Codex、antigravity 的应用缓存。名单放在配置里，可以修改。

### B 档：只报告

MetalMax 工作区 `build/`、Claude `vm_bundles`、Codex 与 Claude Code 会话记录、Android SDK 与模拟器、Office 等大应用、`Downloads`、超过 30 天未改动的 `node_modules`。

### C 档：硬编码禁止

系统目录、钥匙串、iCloud Drive、照片、邮件、信息、`.ssh`、`.gnupg`、任何 `.git`、本仓库、微信数据目录。

## 4. 技术方案

| 项 | 决定 |
|---|---|
| 形态 | SwiftUI 主窗口 + 菜单栏图标（显示剩余空间） |
| 系统 | macOS 26，仅 arm64，Swift 6 严格并发 |
| 工程 | **Swift Package Manager + 打包脚本**，不用 Xcode 和 XcodeGen |
| 依赖 | 无第三方库 |
| 网络 | App 不联网 |
| 位置 | `MacOS/app-dev/CleanSweep/`（名称沿用手册，可改） |

**为什么不用 Xcode**：本机只装了 Command Line Tools（Swift 6.3.3），没有 Xcode；磁盘只剩约 36G。已在临时目录验证：

- SwiftUI、`@Observable`、`MenuBarExtra`、`glassEffect` 用 `swift build` 编译通过。
- Swift Testing 直接 `swift test` 报 `no such module 'Testing'`；加上 Command Line Tools 里框架的搜索路径后测试通过，脚本会固定带上这些参数。

代价：没有 SwiftUI 预览和 Instruments，图标只能用 `.icns`（不能用 Icon Composer 的分层图标）。

**结构**

```text
CleanSweep/
  Package.swift
  Sources/CleanCore/   扫描、规则、SafetyGuard、快照、审计日志（不依赖界面）
  Sources/CleanSweep/  SwiftUI 界面
  Tests/CleanCoreTests/
  Resources/           规则 JSON、图标、Info.plist
  scripts/             build.sh、test.sh、install.sh
  AGENTS.md            安全规则（开发与评审共用）
```

另提供命令行入口 `cleansweep scan --json`（只读），方便评审方和以后的对话直接核对扫描结果。

**安全规则**

- 所有删除只经过一个入口，默认演练（dry-run），界面确认后才真正执行。
- 规则 JSON 只能在代码允许的根目录内收窄范围，不能扩大。
- 不拼接执行 shell 命令。
- 每次执行写审计日志到 `~/Library/Application Support/CleanSweep/logs/`。
- 测试只在临时目录里构造假数据，不碰真实主目录。

**签名与权限**：本机没有代码签名证书。临时签名（ad-hoc）每次重新构建都会变，已授予的“完全磁盘访问”会失效。建议你在“钥匙串访问”里建一个自签名的代码签名证书（M1 时我给步骤，由你操作）。第一版尽量做到不授权也能完成 A 档清理，缺权限的项目显示“无法读取”而不是 0。

## 5. 分工

| 角色 | 负责 |
|---|---|
| Claude Opus-5.6 | 主开发：设计、代码、测试、处理评审意见 |
| OpenAI API | UI 素材生成 |
| Codex Astra-6.3 | 安全评审：删除路径、符号链接、竞态、测试缺口 |
| Antigravity Neon | 方案与体验评审、并发和代码质量 |
| 你 | 确认方案、创建证书、授予权限、首次真实清理的验收 |

**评审规则**

- 评审方只读代码、跑临时目录里的测试，不改代码，不对真实主目录执行清理。
- 意见写到 `docs/reviews/`，文件名如 `M2-review-codex-20270103.md`，按 Critical / High / Medium 分级。
- 主开发逐条回应“已修复 / 不采纳及理由”。Critical 和 High 清零才进下一里程碑。
- 调用方式默认用 `model-bridge`；M0 时确认两个指定模型在本机可用，不可用就告诉你，不自行换模型。

**UI 素材**

- 用 `Codex/openai-api/api.py image`（按 API 用量计费）。内容限于 App 图标和 2–3 张空状态插图；界面图标用系统 SF Symbols。
- 先低质量出草稿给你选，定稿再用高质量。总量控制在 20 张以内，超出先问你。
- 提示词只描述画面，不含本机路径或个人信息。
- 仓库不收 ≥500KB 的图片：大图母版不入库（按仓库归档办法登记），入库的素材压到 500KB 以内。

## 6. 里程碑

| 阶段 | 内容 | 验收标准 | 评审 |
|---|---|---|---|
| M0 方案 | 本文件过审 | 你确认第 7 节各项 | Astra、Neon 各一份意见 |
| M1 骨架 | 工程、打包安装脚本、空界面、签名 | `/Applications` 里双击能启动，测试脚本通过 | — |
| M2 扫描与防护（只读） | 规则引擎、大小统计、SafetyGuard、命令行扫描 | 大小与 `du` 抽查一致；禁区、链接穿越、保留名单测试通过；代码中尚无真实删除 | 两方评审，重点 |
| M3 清理执行 | 演练、确认、删除、审计日志 | 假目录全流程通过；首次真实清理由你逐项确认 | 两方评审，重点 |
| M4 报告与增长 | B 档报告、快照对比、交换文件提示 | 能指出两次扫描间增长最多的目录 | Neon |
| M5 界面与素材 | 图标、插图、菜单栏、细节 | 你试用通过 | Neon |

做完 M3 就已经可以替代现在的手工例行清理。提交和推送只在你要求时做。

## 7. 需要你确认

| 问题 | 我的建议 |
|---|---|
| App 名称 | `CleanSweep` |
| 不装 Xcode，用 SwiftPM | 是 |
| 可重新生成的缓存直接删除（不进废纸篓） | 是，执行前列出清单确认 |
| 自签名证书 | 建一个，避免反复授权 |
| 菜单栏常驻 | 要，但不做后台自动清理 |
