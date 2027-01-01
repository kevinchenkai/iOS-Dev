# iCleaner M2 第七轮安全复审（Codex）

| 第六轮问题及同源自查 | 结论 | 复核结果 |
|---|---|---|
| R6-H1 路径分隔符与组合符合并 | **已关闭** | 原四例的扫描与复核均按预期阻断。主目录外和 `.git` 入口报 `launchersUnreadable`，npm 缓存报 `usedByLauncher`，Claude 回退入口报 `currentVersionUnknown`。本次改动另引入前导点处理问题，见 R7-H1。 |
| R6-M1 静态检查漏报读取调用 | **已关闭** | 原五种漏报写法均被拦截。只查询卷容量的写法通过，同一行再查询文件大小仍会失败。新增路径检查的缺口见 R7-M1。 |
| 自查 1　`TreeInspector.linkStaysInside` | **已关闭** | 候选内一层子目录的链接指向 `../../<U+0301>outside`，基线为 `.ready`，新版报 `linkLeavesItem`。绝对路径指向内部时正常放行，改指向名称近似的兄弟目录时阻断。 |
| 自查 2　Gradle 地址里的查询串 | **已关闭** | 保留带中文注释的正常项目，再加入查询符后紧跟组合符的 wrapper。基线仍放行旧缓存和公共缓存，新版两项均无可清理结果，复核均报 `currentVersionUnknown`。 |
| 自查 3　应用进程识别 | **已关闭** | 注入 VS Code 辅助进程，`.app/` 后一级以组合符开头。基线的 ShipIt 更新目录可清理且复核放行，新版扫描和复核均报 `appRunning`。 |

**范围与证据**　仅核实 `3f61055` 至 `c47e640` 的[第六轮回应](./M2-response6-claude-20270101.md)及相关改动。两个提交分别在临时副本运行 `./scripts/test.sh`。目标提交原有 159 个测试通过，加入 7 个补测后共 166 个通过，无编译警告。基线另跑了 4 个对照测试。反例测试断言观察到的错误结果，通过表示复现成功。另在独立临时目录运行 14 组静态检查样例。所有扫描和复核均使用假主目录、注入进程及测试时钟，未扫描或清理真实主目录。

**R6-H1 补充核实**　`pathComponents` 实际按 Unicode 标量 U+002F 分隔，对合法 UTF-8 路径与按斜杠字节分隔结果一致。`isAbsolutePath` 和单个名称中的斜杠、NUL 检查直接使用字节。补测确认，追踪 `src/.git/<U+0301>tool` 时最后记录的位置为 `src`，直接传入含斜杠的单个名称也被拒绝。编译参数同时含组合符、父目录回退和重复斜杠时，扫描和复核均报 `inUse`。

## Critical

无。

## High

### R7-H1　Cursor 会把前导点后多出组合符的目录认作安装残留

**已用测试复现 · 本次改动引入 · 需特意构造。** 未发现正常安装或常用工具会生成这种目录名。以下 `<U+0301>` 代表一个实际的组合尖音符。

**位置**　`Sources/CleanCore/RelativePath.swift:48` 的 `isHidden`，`Sources/CleanCore/CandidateSelection.swift:324–337` 的 `cursorVersions`。

**场景**　在假主目录的 `.local/share/cursor-agent/versions` 中安装正常版本 `2026.10.16-bbb`，让启动入口指向它。另建下列三个目录，各只有 `notes.txt`，无启动文件，均满足静置时间。

| 目录名称 | `3f61055` | `c47e640` |
|---|---|---|
| `.2026.12.15-ddd` | 可清理 | 可清理 |
| `.x2026.12.15-ddd` | `unrecognizedName` | `unrecognizedName` |
| `.<U+0301>2026.12.15-ddd` | `unrecognizedName` | **第 2 档 `.ready`，复核放行** |

已核对异常项的名称字节与创建时一致，`recheck([item])` 返回空问题字典。若 M3 沿用此结论，确认清理后会将不符合版本格式的整个目录移入废纸篓。

**原因与最小修改**　`isHidden` 按首字节认出点，随后 `name.dropFirst()` 按 Swift 的一个 `Character` 去掉了点和组合符，剩余文本恰好能通过日期校验。只在 `cursorVersions` 的隐藏目录分支去掉一个点标量，例如 `String(name.unicodeScalars.dropFirst())`。已在补测中确认这样保留的组合符会使 `ToolVersion.dated` 返回 `nil`。将上表三例加入回归测试，并断言异常目录不进入可清理清单。

## Medium

### R7-M1　新增的路径拆分静态检查依赖固定空格和单行格式

**已用测试复现 · 普通 Swift 排版即可触发。** `scripts/check-readonly.sh:33,52–53` 的 `SPLIT` 与 `violations`。

在非豁免的 `Sources/Probe.swift` 中逐个放入样例，仅运行静态检查。标准写法 `path.split(separator: "/")`、`path.hasPrefix("/")`、`name.contains("/")` 均返回 1。以下三种写法均返回 0。

```swift
path.split(separator:"/")
path.split(
    separator: "/", omittingEmptySubsequences: false
)
path.hasPrefix(
    "/"
)
```

检查表达式写死了冒号后的一个空格，逐行匹配也无法看到下一行参数。这会漏报后续重新引入的按字符拆路径代码。本次未发现生产代码因此新增越权读取。

**最小修改**　在路径检查中允许参数标签两侧的可选空白，并在匹配前合并这些调用跨行的参数。把三例加入脚本自测，保留 `pathComponents(path)` 应通过的对照。

## 结论

R6-H1、R6-M1 和三项同源自查均已关闭。本轮新增 1 项 High、1 项 Medium。唯一的 High 需要特意构造，影响第 2 档废纸篓候选。按仓库的里程碑要求，建议修复 R7-H1 并验证后，再进入仅用假数据的 M3。

**暂不通过**
