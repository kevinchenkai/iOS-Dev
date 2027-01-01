# iCleaner 执行方案

日期：2027-01-01　产出：Claude　状态：**第 2 版**，已按 M0 两份评审修订；M1 已完成，M2 已开发完、待评审

参考：[macOS_26_Junk_Cleaner_Dev_Handbook.html](./macOS_26_Junk_Cleaner_Dev_Handbook.html)（Gemini 给的建议）。评审意见与回应见 [reviews/](./reviews/)。

## 1. 目标

把反复手工做的清理做成一个自用的原生 App，打开即可完成一次例行清理：

1. **看现状**：剩余空间、交换文件、开机天数；交换文件过大时提示重启。
2. **A 档清理**：扫描可重新生成的缓存和旧版本，预览、确认后执行。
3. **B 档只报告**：大目录列出大小和删除代价，可在 Finder 中打开，也可复制一段给 AI 会话的提示词。
4. **解释增长**：每次扫描存一份快照，下次直接显示“哪个目录多了多少”。

**第一版不做**：App 卸载器、矩形树图、系统级（root）清理、定时自动删除、App 内调用大模型、上架分发。

## 2. 对 Gemini 手册的取舍

总体方向可用：原生 SwiftUI、关闭沙盒、按风险分级、按实际分配块统计、不跟随符号链接、用临时目录测试。下面几处不能照抄：

| 手册做法 | 问题 | 本方案改为 |
|---|---|---|
| `SafetyGuard` 用禁区黑名单 | `Desktop`、`Documents` 只拦目录本身，子项放行；`~/Work` 没有保护 | 每条规则一个精确的白名单根；禁区和保留名单先判 |
| 只检查目标末级是否为符号链接，且用 `try?` 吞掉错误 | 父目录是链接时会碰到外面；读取失败等于放行 | 从主目录逐级打开、任何一级都不跟随链接；读取失败一律跳过 |
| 大小统计用 `.skipsPackageDescendants` | 遍历中遇到的 `.app` 等包会漏算 | 遍历包内部 |
| 清理记录对目录直接取分配大小 | 不递归，缺值还当成 0 | 记录扫描阶段递归算出的大小，并注明是估算 |
| 一律移入废纸篓 | 手册有意优先可恢复性，但不清空就不释放空间 | 只对已确认可重新生成的下载缓存直接删除，其余进废纸篓 |
| `~/Library/Caches/*` 默认全选 | 排除项太少，覆盖到要保留的应用 | 逐条列规则，不做整目录通配 |
| 硬链接去重只在单次扫描内，不检查跨卷 | 释放量虚高，可能走进挂载点 | 有清单外硬链接的文件不计入释放量；不跨卷 |

## 3. 清理规则

### 3.1 A 档：可执行（精确规格）

路径都相对主目录。根目录写死在代码里，只处理根目录下符合条件的子项，不处理根目录本身。

| 规则 ID | 根目录 | 处理对象 | 保留与跳过 | 方式 | 默认 |
|---|---|---|---|---|---|
| `claude-cli-versions` | `.local/share/claude/versions` | 旧版本链接 `<版本>` 与它指向的 `bundles/<版本>@<哈希>`，作为一组 | 最新 2 个、所有启动入口指向的、正在运行的；没有对应链接的 bundle（可能正在安装）；24 小时内变动过的 | 废纸篓 | 勾选 |
| `cursor-agent-versions` | `.local/share/cursor-agent/versions` | 旧版本目录；以 `.` 开头的未完成更新残留 | 启动入口指向的、比当前更新的完整版本、正在运行的；24 小时内变动过的；`.install.lock` 24 小时内动过则整条跳过 | 废纸篓 | 勾选 |
| `homebrew-downloads` | `Library/Caches/Homebrew/downloads` | 已下载完的文件 | `*.incomplete`；不碰 `api/`、`bootsnap/` 等 | 直接删除 | 勾选 |
| `npm-cacache` | `.npm` | 仅 `_cacache` 整项（内容和索引不拆开） | `_npx`、`_logs` 等不碰 | 直接删除 | 勾选 |
| `pip-http` | `Library/Caches/pip` | 仅 `http`、`http-v2` | 本地构建的 `wheels` 不碰 | 直接删除 | 勾选 |
| `node-gyp-headers` | `Library/Caches/node-gyp` | 名称为版本号的目录 | 其他名称 | 直接删除 | 勾选 |
| `playwright-browsers` | `Library/Caches/ms-playwright` | `<浏览器>-<版本号>` 目录 | `.links` 等登记信息 | 废纸篓 | **不勾选**，注明要手动重装 |
| `puccinialin-toolchain` | `Library/Caches/puccinialin` | 子目录 | — | 废纸篓 | **不勾选**，注明要重新下载 |

共同条件：对应工具没有在运行，且最近一段时间没有变动（版本目录 24 小时，缓存 1 小时）。“查不出来”按占用处理。

### 3.2 只报告（第一版没有执行入口）

| 规则 ID | 位置 | 为什么不清 |
|---|---|---|
| `lark-update` | `Library/Application Support/LarkShell/update` | 实测里面只有更新器 `darwin-updater` 本身，删了可能更新不了 |
| `shipit-staging` | `Library/Caches/*.ShipIt` | 可能是下载好、等退出后安装的更新；实测目前只剩日志和状态文件 |
| `electron-pending` | `Library/Application Support/Caches/{baidunetdisk,ynote-desktop}-updater` | 实测目前为空，没有样本核对格式 |
| `gemini-updates` | `Library/Caches/com.google.GeminiMacOS/Updates` | 同上 |
| `google-updater-crx` | `Library/Application Support/Google/GoogleUpdater/crx_cache` | 多个 Google 应用共用；实测几乎为空 |
| `agy-old` | `.local/bin/agy.*.old` | 本机目前没有样本，命名规则和回滚约定未知 |
| `npx-cache` | `.npm/_npx` | 正在运行的 MCP 服务可能用着 |
| `conda-pkgs` | `miniconda3/pkgs` 等 | 硬链接多，实际释放量远小于显示值 |

更新包这几项，等本机真的出现一次更新包、核对过格式后，再逐个改成可执行。

M4 再加入大目录：MetalMax `build/`、Claude `vm_bundles`、Codex 与 Claude Code 会话记录、Android SDK 与模拟器、Office 等大应用、`Downloads`、超过 30 天未改动的 `node_modules`。

### 3.3 保留名单

| 应用 | 路径前缀（相对 `Library/`，另有说明的除外） |
|---|---|
| 微信 | `Caches`、`Application Support`、`Containers`、`Group Containers` 下的 `com.tencent.xinWeChat*`、`*.com.tencent.xinWeChat*` |
| Edge | `Caches/Microsoft Edge`、`Caches/com.microsoft.edgemac*`、`Caches/com.microsoft.EdgeUpdater`、`Application Support/Microsoft Edge`、`Application Support/Microsoft/EdgeUpdater` |
| Chrome | `Caches/Google/Chrome`、`Caches/com.google.Chrome*`、`Application Support/Google/Chrome` |
| Codex | `Caches/Codex`、`Caches/com.openai.codex*`、`Application Support/Codex`、`Application Support/com.openai.codex`；主目录 `.codex`、`.cache/codex-runtimes` |
| antigravity | `Caches/com.google.antigravity*`、`Application Support/Antigravity`；主目录 `.antigravity*`、`.gemini` |

Chrome 自己的 `component_crx_cache`、`extensions_crx_cache` 和 `com.google.antigravity.ShipIt` 都服从保留名单。配置里可以增加保留项；内置项要改代码才能移除。

### 3.4 禁区（硬编码）

- 主目录以外的一切路径。
- 主目录下：`Work`（含本仓库）、`Desktop`、`Documents`、`Downloads`、`Pictures`、`Movies`、`Music`、`.Trash`、`.ssh`、`.gnupg`、`.aws`、`.kube`。
- `Library` 下：`Keychains`、`Mobile Documents`、`CloudStorage`、`Photos`、`Messages`、`Mail`、`Cookies`、`Preferences`、`Containers`、`Group Containers`、`Application Support/MobileSync`、`Application Support/iCleaner`。
- 任何位置名为 `.git` 的文件或目录；候选项内部含有它时，整组跳过。

判断顺序：**禁区 → 保留名单 → 规则**。比较路径时忽略大小写并统一 Unicode 写法。候选项是禁区或保留项的上级目录时同样拒绝。

## 4. 技术方案

| 项 | 决定 |
|---|---|
| 形态 | SwiftUI 主窗口 + 菜单栏图标（显示剩余空间） |
| 系统 | macOS 26，仅 arm64，Swift 6 语言模式 |
| 工程 | Swift Package Manager + 打包脚本，不用 Xcode |
| 依赖与网络 | 无第三方库，不联网 |
| 位置 | `iOS-Dev` 仓库的 `iCleaner/`，bundle ID `com.local.icleaner` |
| 签名 | 自签名证书 `iCleaner Local Signing`，已建好并启用 |

```text
iCleaner/
  Sources/CleanCore/     规则、扫描、SafetyGuard（不依赖界面）
  Sources/iCleaner/      SwiftUI 界面
  Sources/icleaner-cli/  只读命令行：icleaner-cli scan [--json]
  Tests/CleanCoreTests/
  Resources/ scripts/ docs/
  AGENTS.md              安全规则（开发与评审共用）
```

规则写在代码里，不需要随包附带规则文件，因此没有“装好后找不到资源”的问题。

### 4.1 安全规则

**路径**

- 从主目录的目录句柄出发，按固定的路径分量逐级打开，任何一级是符号链接都拒绝，根目录也一样。
- 拒绝空分量、`.`、`..`、含 `/` 的分量。
- 符号链接默认不能作为处理对象。唯一例外是 Claude CLI 的版本链接：只移动链接本身，它指向的 bundle 作为独立对象另行校验，不从链接目标推导权限。
- 不跨卷；不属于当前用户、带系统保护或锁定标记、类型不明的，一律跳过。

**整棵子树**

- 校验父目录不等于允许处理整棵子树。扫描时为每个候选项记录完整清单：相对路径、卷与文件 ID、类型、大小、修改时间、状态变更时间。
- 子树里有 `.git`、读不到的目录、云端占位文件、挂载点或不明类型时，整组跳过。
- 执行前重新枚举并与清单比对，多一项、少一项、变一项都跳过并要求重扫。
- M3 执行时只处理清单内的对象，目录只在确认为空后移除，不做“剩下的一起递归删”。

**规则与配置**

- 可执行的范围和方式写死在代码里。配置文件 `~/Library/Application Support/iCleaner/config.json` 只能收窄：停用规则、多保留几个版本、延长静置时间、增加保留路径。
- 配置里有未知字段、未知规则或放宽的值时，整份配置视为无效，所有项目只能看不能执行。

**占用判断**：用系统接口读取进程的可执行文件路径和参数，不启动外部命令。结果分空闲、占用、未知三种，未知按占用处理。进程参数可能含密钥，只在内存里匹配，不显示、不记录。

**iCloud**：进程启动时关闭“自动下载云端文件”，扫描只读元数据、不打开文件内容，遇到占位文件就跳过。

**执行（M3）**

- 删除类调用只出现在唯一的执行文件里，`test.sh` 静态检查。
- 三种方式分开：只报告、进废纸篓、直接删除。确认界面按后两种分组，列出精确路径和大小，可逐条取消；直接删除注明无法撤销。
- 进废纸篓失败就报错，不改成直接删除。
- 审计日志用 JSON Lines 逐条落盘：动手前写计划，每项完成后写结果。日志写不进去就不开始；中途写失败就停止。权限 `0600`，保留最近 90 天。
- 同一时间只执行一批；崩溃重启后只核对，不自动重做。

**并发边界**：句柄逐级打开能防住父目录被替换，但最后一级名称在“核对”和“移动”之间仍有极短的窗口，系统没有“身份匹配才移动”的接口。本方案用占用判断和静置时间降低风险，不声称完全消除；也不防御本机上蓄意对抗的程序。

### 4.2 大小口径

- **占用**：按实际分配块统计，同一候选项内硬链接只算一次，与 `du` 一致。
- **预计释放**：只算该文件独占的块。与其他克隆共享的块、在候选项之外还有硬链接的文件都不计入，所以是偏保守的估算。
- **实际变化**：M3 执行前后各读一次卷剩余空间，单独显示，不与估算混用。

## 5. 分工

| 角色 | 负责 |
|---|---|
| Claude Opus-5.6 | 主开发：设计、代码、测试、处理评审意见 |
| OpenAI API | UI 素材生成 |
| Codex Astra-6.3 | 安全评审：删除路径、符号链接、竞态、测试缺口 |
| Antigravity Neon | 方案与体验评审、并发和代码质量 |
| 用户 | 授予权限、首次真实清理的验收 |

**评审规则**

- 评审方只读代码、跑临时目录里的测试，不改代码，不对真实主目录执行清理。
- 意见写到 `docs/reviews/`，按 Critical / High / Medium 分级；主开发逐条回应“已修复 / 不采纳及理由”。Critical 和 High 清零才进下一里程碑。
- 每个里程碑做完再送审。调用方式默认用 `model-bridge`，指定模型不可用就告诉用户，不自行换模型。

**UI 素材**：用 `api.py image`（按量计费），限 App 图标和 2–3 张空状态插图，界面图标用 SF Symbols。先出低质量草稿给用户选，总量 20 张以内。提示词不含本机路径和个人信息，入库图片小于 500KB。

## 6. 里程碑

| 阶段 | 内容 | 验收标准 | 评审 |
|---|---|---|---|
| M0 方案 | 本文件 | 两份评审已逐条回应 | 已完成 |
| M1 骨架 | 工程、打包安装脚本、空界面、签名 | 双击能启动，测试通过，签名依据绑定证书 | 已完成 |
| M2 扫描与防护（只读） | 规则引擎、大小统计、SafetyGuard、命令行扫描、扫描结果页 | 见 6.1 | 两方，重点 |
| M3 清理执行 | 确认、执行、审计日志 | 见 6.2 | 两方，重点 |
| M4 报告与增长 | 大目录报告、快照对比、交换文件提示 | 能指出两次扫描间增长最多的目录；只比较完整且口径相同的扫描；快照原子写入、限量保留；复制给 AI 的内容默认脱敏并可预览；交换文件提示写明阈值（默认 4 GB，可改） | Neon |
| M5 界面与素材 | 图标、插图、菜单栏、细节 | 深浅色都正常；关窗后能从菜单栏重新打开；素材小于 500KB；用户试用通过 | Neon |

### 6.1 M2 验收

- 大小与 `du` 一致；另测包、稀疏文件、硬链接、克隆、无权限目录。
- 链接穿越（父目录、根目录、末级）、大小写和 Unicode 变体、非法路径分量、嵌套 `.git`、保留名单、禁区全部有测试。
- 配置放宽、未知字段、未知规则都被拒绝。
- 清单比对能发现新增、删除、改写和替换。
- 占用、锁、静置时间不足时跳过并说明原因；进程信息读不到时按占用处理。
- 扫描可随时取消，取消后不产生结果。
- 源码里没有删除类 API（`test.sh` 静态检查）。

### 6.2 M3 验收

分两步，顺序不能颠倒：

1. **假数据**：在临时目录跑通全流程。注入父目录替换、同名替换、预览后新增文件，外部哨兵文件必须原样不动。模拟日志写失败、废纸篓不可用、中途取消、重复点击。两方评审同一版本，Critical 和 High 清零。
2. **真实数据**：用户在已安装的 App 里先看演练结果，再单选一项进废纸篓的低风险项目，验证能找回、日志正确。之后再由用户单独验收直接删除。清理后确认 `claude`、`cursor-agent`、`brew`、`npm` 仍能正常使用。

做完 M3 就可以替代现在的手工例行清理。

## 7. 已确认事项

| 问题 | 结论 |
|---|---|
| App 名称与位置 | iCleaner，`iOS-Dev/iCleaner/` |
| 不装 Xcode，用 SwiftPM | 是 |
| 可重新生成的缓存直接删除 | 是，确认后执行；其余进废纸篓 |
| 自签名证书 | 已建好 |
| 菜单栏常驻 | 是，不做后台自动清理 |
| 提交与推送 | 可定期提交并推送，仓库公开 |
| 评审时机 | 做完再送审（用户 2027-01-01 确认） |
