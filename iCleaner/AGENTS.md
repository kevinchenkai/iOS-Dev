# iCleaner 开发与评审规则

自用的 macOS 清理工具，路径处理出错就可能毁掉真实数据。开发方和评审方都遵守本文件，和用户用中文沟通。

方案：`docs/junk-cleaner-execution-plan-claude-20270101.md`。手册 `docs/macOS_26_Junk_Cleaner_Dev_Handbook.html` 仅供参考，方案第 2 节列了不能照抄的地方。

方案写成后有几处改动，以这里为准：

- 名称是 iCleaner，不是 CleanSweep；位置是 `iOS-Dev` 仓库下的 `iCleaner/`。
- 命令行工具叫 `icleaner-cli`。本机磁盘不区分大小写，叫 `icleaner` 会和 App 的可执行文件互相覆盖。

## 红线

1. 开发和测试期间，不对用户的真实文件执行任何删除或移动。删除逻辑只在临时目录的假数据上验证。
2. 首次真实清理由用户在界面里逐项确认，任何 AI 都不代为触发。
3. 可以定期提交并推送到 `main`（用户 2027-01-01 授权），提交前 `test.sh` 必须通过。不强制推送，不改写已推送的历史。
   远端 `kevinchenkai/iOS-Dev` 是公开仓库：不写密钥、个人信息和真实扫描结果，提交邮箱用 GitHub noreply 地址。`docs/reviews/` 可以入库。
4. 创建证书、授予“完全磁盘访问权限”由用户操作，只提供步骤。
5. 不安装大型工具（磁盘紧张），不引入第三方依赖，App 不联网。

## 删除安全

- 所有删除只经过一个入口，默认演练；界面确认后才真正执行。
- 用白名单：只能处理规则声明的根目录之下的项，不能处理根目录本身。禁区黑名单是第二道防线。
- 规则 JSON 只能在代码允许的范围内收窄，不能扩大范围，也不能放宽处理方式。
- 校验时解析整条路径的真实位置，确认仍在规则根目录内；执行前再校验一次。比较路径时要考虑磁盘不区分大小写。
- 校验失败、读取失败、状态不明时一律跳过并说明原因。
- 可重新生成的缓存经确认后直接删除，其余一律进废纸篓。进废纸篓失败时不能改成直接删除。
- 不拼接 shell 命令。
- 每次执行写审计日志到 `~/Library/Application Support/iCleaner/logs/`。
- 菜单栏常驻，但不做任何自动清理。

**禁区（硬编码，规则无法绕过）**：系统目录、钥匙串、iCloud Drive、照片、邮件、信息、`.ssh`、`.gnupg`、任何 `.git`、本仓库、微信数据目录。

**保留名单（默认不扫不删）**：微信、Edge、Chrome、Codex、antigravity 的应用缓存。

## 统计与扫描

- 按实际分配的磁盘块统计，硬链接去重，遍历 `.app` 等包的内部，不跟随符号链接。
- 不触发 iCloud 文件下载。
- 没有权限时显示“无法读取”，不显示 0。

## 本机实测经验（规则和测试都要覆盖）

- Claude CLI：`~/.local/share/claude/versions/<版本>` 是指向 `bundles/<版本>@哈希` 的软链接，两者要一起删；`~/.local/bin/claude` 指向当前版本。
- `npm cache clean` 只清 `~/.npm/_cacache`，不清 `_npx`，释放量不能按整个 `~/.npm` 算。
- 应用更新包可能在应用重启后自己清掉，执行前要重新核对是否还在。
- 交换文件在另一个卷上，但共用磁盘空间；“剩余空间”下降不一定是文件增长。
- 系统的 `code_sign_clone` 临时目录是 APFS 克隆，按目录统计会严重虚高。
- conda 缓存有大量硬链接，实际释放量远小于显示值，第一版只显示。

## 工程

- macOS 26、arm64、Swift 6 语言模式，只用 SwiftPM 和 Command Line Tools，不用 Xcode。
- `Sources/CleanCore/` 是核心逻辑，不依赖界面；`Sources/iCleaner/` 是 SwiftUI 界面。
- 核心逻辑的根目录由参数传入，测试用临时目录，不写死真实主目录。

```bash
./scripts/test.sh      # 静态检查 + 单元测试；不要直接跑 swift test，会找不到 Testing 模块
./scripts/build.sh     # 打包并签名到 dist/iCleaner.app
./scripts/install.sh   # 构建并安装到 /Applications
```

- `test.sh` 会拦截源码里的删除类 API，M3 之前必须是零命中。M3 起只对唯一的删除入口文件放行。
- 改完代码必须跑 `test.sh`，并确认没有编译警告。

## 评审

- 评审方只读代码、只跑临时目录里的测试，不改代码，不对真实主目录执行清理。
- 意见写到 `docs/reviews/`，按 Critical / High / Medium 分级。
- 主开发逐条回应“已修复”或“不采纳及理由”。Critical 和 High 清零才进入下一个里程碑。
