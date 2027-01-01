# iCleaner 开发与评审规则

自用的 macOS 清理工具，路径处理出错就可能毁掉真实数据。开发方和评审方都遵守本文件，和用户用中文沟通。

方案：`docs/junk-cleaner-execution-plan-claude-20270101.md`。手册 `docs/macOS_26_Junk_Cleaner_Dev_Handbook.html` 仅供参考，方案第 2 节列了不能照抄的地方。

清理规则的精确路径和分档以 `docs/cleaning-rules.md` 为准，保留名单、禁区和验收标准以方案为准，改代码时同步更新。命令行工具叫 `icleaner-cli`：本机磁盘不区分大小写，叫 `icleaner` 会和 App 的可执行文件互相覆盖。

## 红线

1. 开发和测试期间，不对用户的真实文件执行任何删除或移动。删除逻辑只在临时目录的假数据上验证。
2. 首次真实清理由用户在界面里逐项确认，任何 AI 都不代为触发。
3. 可以定期提交并推送到 `main`（用户 2027-01-01 授权），提交前 `test.sh` 必须通过。不强制推送，不改写已推送的历史。
   远端 `kevinchenkai/iOS-Dev` 是公开仓库：不写密钥、个人信息和真实扫描结果，提交邮箱用 GitHub noreply 地址。`docs/reviews/` 可以入库。
4. 创建证书、授予“完全磁盘访问权限”由用户操作，只提供步骤。
5. 不安装大型工具（磁盘紧张），不引入第三方依赖，App 不联网。

## 删除安全

细则见方案 4.1。最容易踩错的几条：

- 所有删除和移动只经过 `CleanExecutor`，默认只演练，界面确认后才真正执行。会修改文件的系统调用只写在 `FileChanges.swift`。
- `CleanExecutor.isReleasedForRealHome` 是真实主目录的开关，两方评审通过、轮到用户验收时才能改成 true。
- 写完“即将动手”的日志之后再做最后一次整树核对，核对和动手之间不做别的事。一组有几个处理对象时，轮到哪个再核对哪个。新增测试要能在这个时刻注入改动（`onStep`）。
- 退回、放回和清旧日志之前，先按 `FileID` 或内容确认是自己的东西，不能只看名称。说不清的原样留着，如实报“只完成了一部分”。
- 审计日志是数据不是指令：只能通过 `CleanHistory.load` 使用，它会先核对再访问磁盘。新增规则时，在 `everyRealItemPassesLogCheck` 里加样本，否则清完放不回来。
- 动手时的配置必须和复核时的是同一份。核对到做完都拿着配置锁，耗时的核对全部结束后再查一次配置，中间不插别的事。
- 放回原处在界面里只由 `HistoryModel` 发起，退出 App 时会等它做完。
- 新建会被并发争抢的文件时，不要直接用 `O_CREAT`：本机实测系统会偶发报“不存在”，和是否同时加锁无关。写法见 `lockFile`。
- 判断顺序固定：禁区 → 保留名单 → 规则。规则的根目录和分档写死在代码里，配置只能收窄。分档决定处理方式，拿不准的放“由你决定”，不要默认勾选。
- 路径从主目录句柄逐级打开，任何一级都不跟随符号链接。不要先验证再用字符串路径重新查找。
- 父目录通过校验不等于整棵子树可以处理。执行前按扫描清单逐项比对，有差异就整组跳过。
- 比较名称时，拦截用宽松写法（`normalizedName`），放行用严格写法，不能混用。
- 拆路径只用 `RelativePath.swift` 里的 `pathComponents`、`isAbsolutePath`，不要用 `split(separator: "/")`、`hasPrefix("/")`：Swift 按显示的字符拆分，斜杠后面有组合符时会漏掉一级。`test.sh` 会检查。
- 按格式放行的名称，去掉固定的开头和结尾只用 `middle(of:prefix:suffix:)`，不要自己判断后再 `dropFirst`：同一个名称不能先按字节认、再按字符截。新加这类规则时，在 `StrictNameTests` 里加一个样本。
- 判断是不是同一个文件用 `FileID`，不用名称。
- 访问任何位置之前先检查能不能读，连元数据也一样；不能读就停，并按“说不清”跳过。底层读取只写在 `DirectoryHandle.swift` 和 `LinkTrace.swift`，它们负责这一步，`test.sh` 会检查。
- 判断谁在用某个版本时，链接经过的每一处都算，不能只看终点；判断哪个是当前版本时只看终点。
- 读取失败、状态不明、查不出是否占用，一律跳过并说明原因。不要用 `try?` 吞掉安全判断里的错误。
- 只有第 1 档的下载缓存经确认后直接删除，其余一律进废纸篓；进废纸篓失败不能改成直接删除。
- 不启动外部命令。进程参数可能含密钥，不显示、不记录。
- 菜单栏常驻，但不做任何自动清理。

## 统计与扫描

- 占用按实际分配块统计，与 `du` 一致；预计释放只算独占的块。两个数字不能混用。
- 只读元数据，不触发 iCloud 下载。除了 `~/Work` 下的 `gradle-wrapper.properties`，不打开文件内容。
- 没有权限时显示“无法读取”，不显示 0。

## 本机实测经验（规则和测试都要覆盖）

- Claude CLI：`~/.local/share/claude/versions/<版本>` 是指向同目录下 `bundles/<版本>@哈希/…` 的软链接，两者要一起删；`~/.local/bin/claude` 指向当前版本。
- `npm cache clean` 只清 `~/.npm/_cacache`，不清 `_npx`，释放量不能按整个 `~/.npm` 算。
- cursor-agent：`versions/` 下以 `.` 开头、缺少启动文件的目录是没完成的更新残留。版本名里的哈希没有先后，同一天的版本分不出新旧。
- `npm exec` 启动的 MCP 服务会长期运行，不能据此判断 npm 正在安装。
- 应用更新包可能在应用重启后自己清掉，执行前要重新核对是否还在。
- 交换文件在另一个卷上，但共用磁盘空间；“剩余空间”下降不一定是文件增长。
- 系统的 `code_sign_clone` 临时目录是 APFS 克隆，按目录统计会严重虚高。
- conda 缓存有大量硬链接，实际释放量远小于显示值，第一版只显示。

## 工程

- macOS 26、arm64、Swift 6 语言模式，只用 SwiftPM 和 Command Line Tools，不用 Xcode。
- `Sources/CleanCore/` 是核心逻辑，不依赖界面；`Sources/iCleaner/` 是 SwiftUI 界面；`Sources/icleaner-cli/` 是只读命令行。
- 核心逻辑的根目录由参数传入，测试用临时目录，不写死真实主目录。

```bash
./scripts/test.sh      # 静态检查 + 单元测试；不要直接跑 swift test，会找不到 Testing 模块
./scripts/build.sh     # 打包并签名到 dist/iCleaner.app
./scripts/install.sh   # 构建并安装到 /Applications
./scripts/check-sizes.sh                # 把扫描结果和 du 对比，只读
swift run icleaner-cli scan [--json]    # 扫描真实主目录，只读
swift run icleaner-cli rehearse         # 再把可清理的项演练一遍，同样只读
```

- `test.sh` 会先跑 `check-readonly.sh`：启动外部命令的 API 哪里都不许有；修改文件的系统调用、移动和删除、写自己的数据、真正动手的开关、放回原处，各自只对固定的文件放行。加新的例外要先说明理由。
- 改完代码必须跑 `test.sh`，并确认没有编译警告。
- 并发测试要在一次测试里重复很多轮，跑一遍通过不算数。测试时好时坏就是有问题，先查清再提交。

## 评审

- 评审方只读代码、只跑临时目录里的测试，不改代码，不对真实主目录执行清理。
- 意见写到 `docs/reviews/`，按 Critical / High / Medium 分级。
- 主开发逐条回应“已修复”或“不采纳及理由”。Critical 和 High 清零才进入下一个里程碑。
