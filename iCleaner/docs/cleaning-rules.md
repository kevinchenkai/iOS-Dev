# iCleaner 清理规则

规则的精确路径和条件以本文件为准，代码在 `Sources/CleanCore/Rules.swift`，两边要同步修改。安全机制见[方案](./junk-cleaner-execution-plan-claude-20270101.md)第 4.1 节。

## 分档

| 档 | 名称 | 判断标准 | 方式 | 默认 |
|---|---|---|---|---|
| 1 | 放心清理 | 官方工具的下载缓存，需要时会自动重新下载 | **直接删除**，无法撤销 | 勾选 |
| 2 | 旧版本与残留 | 已被新版本取代，或没下载完；程序能确认当前版本是哪个 | 废纸篓 | 勾选 |
| 3 | 由你决定 | 能清，但有代价，或程序判断不了值不值得 | 废纸篓 | 不勾选 |
| 4 | 只看大小 | 含数据、删了找不回，或应该用别的工具清理 | 没有执行入口 | — |

分档直接决定处理方式和默认勾选，单条规则不能例外。进废纸篓的内容要清空废纸篓后才释放空间。

**新内容放哪一档**：有一点说不清就往下放。删了会丢数据的放第 4 档；有代价或不确定的放第 3 档；能证明当前版本不受影响的才放第 2 档；第 1 档只收官方说明可以随时重建的下载缓存，增加前要先改方案。

## 所有档都适用

1. 判断顺序固定：禁区 → 保留名单 → 你在配置里保留的路径 → 规则。
2. 出现下面任何一种情况就跳过，并写明原因：
   - 正在使用，或查不出是否在使用。有一个进程读不全就全部跳过，扫描结果顶部会写明是哪个应用的哪个进程；多半是应用更新后留下的旧进程，退出它再扫描
   - 最近变动过（缓存 1 小时，版本、更新包和 npx 缓存 24 小时）
   - 里面有 `.git`、读不到的目录、没下载到本机的云端文件、别人的或锁定的文件、指向外部或说不清指向哪里的链接
   - 有启动入口（`~/.local/bin` 等目录里的链接）指向它，或中途经过它
   - 启动入口没有读全，或有入口要经过不能访问的位置（禁区、外置磁盘等，见方案 3.4）才知道通向哪里：它可能指向任何一项，所以第 1 到 3 档整档不清，界面会写明是哪个入口
   - 名称不符合预期格式；有固定格式的名称只认 ASCII 字符
3. 点“清理…”先演练一遍，列出能清的和会跳过的；你确认之后才动手。动手前每一项再核对一次，和你确认时不一样就跳过。
4. 进废纸篓的项，名称前面会加上规则名（例如“Claude CLI 旧版本 2.1.1”），在“清理记录”里可以放回原处。同一项有几个文件时要都还在才能放回，少了一个就不放。需要先给 iCleaner“完全磁盘访问权限”，步骤见 [signing.md](./signing.md)。
5. 点“始终保留”的项，以后不再列为可清理，可以随时取消。
6. 所有清理都要你在界面里确认，没有自动清理。

路径都相对主目录。只处理表里写明的子项，不处理根目录本身。

## 第 1 档　放心清理

| 规则 | 位置 | 处理对象 | 不碰 |
|---|---|---|---|
| `homebrew-downloads` | `Library/Caches/Homebrew/downloads` | `<64 位哈希>--<文件名>` | `*.incomplete`、其他文件名、`api/` |
| `npm-cacache` | `.npm` | `_cacache` | `_npx`、`_logs` |
| `pip-http` | `Library/Caches/pip` | `http`、`http-v2` | 本地构建的 `wheels` |
| `node-gyp-headers` | `Library/Caches/node-gyp` | 名称是版本号的目录 | 其他名称 |

对应工具正在运行时跳过。

## 第 2 档　旧版本与残留

| 规则 | 位置 | 清什么 | 保留什么 |
|---|---|---|---|
| `claude-cli-versions` | `.local/share/claude/versions` | 旧版本链接和它指向的程序包，两者一起 | 最新 2 个、当前启动的、正在运行的；被其他版本或链接用到的；没有链接指向的程序包 |
| `cursor-agent-versions` | `.local/share/cursor-agent/versions` | 旧版本；`.` 开头、缺启动文件的更新残留 | 当前启动的、更新的、和当前同一天的；被其他版本或链接用到的；有启动文件但不正常的；安装锁 24 小时内动过则整条跳过 |
| `grok-versions` | `.grok/downloads` | `grok-<版本>-macos-aarch64` 旧版本 | 当前启动的；名称里没有版本号的 |
| `gradle-unused` | `.gradle` | 旧版本的 `caches/<版本>`、`wrapper/dists/gradle-<版本>-*`、`daemon/<版本>`，作为一组 | `~/Work` 里有项目在用的；比**所有**在用版本都更新的 |
| `cursor-code-cache` | `Library/Application Support/Cursor/CachedData` | 旧版编译缓存 | 最近的 2 份；要先退出 Cursor |
| `vscode-code-cache` | `Library/Application Support/Code/CachedData` | 同上 | 最近的 2 份；要先退出 VS Code |

- **当前版本**：启动入口最终启动的就是这个版本的启动文件才算，只是路过它的目录不算。确认不了就整条跳过（编译缓存除外）：入口找不到、断开了，它指向的程序当前用户不能启动，或者有入口启动的是版本目录里认不出版本的程序（例如自己留的回退版本）。
- **版本之间的引用**：查遍整个版本目录里的链接，包括各版本内部。链接经过的每一处都算在用，不只看终点。有链接读不出来，或者要进入 `.git`、禁区或主目录外不能访问的位置才能查清，就整条跳过。
- **版本号**只认工具自己的写法：没有前导零，后缀只认 `-beta.1`、`-rc2` 这类。`2.1.3-backup` 之类可能是你自己留的，列为跳过。
- **有多个启动入口**时以最旧的那个为准，比它新的版本都保留。
- **编译缓存**的名称看不出版本，按目录变动时间保留最近 2 份，时间相同的一起保留。误清了下次启动会自动重建。
- **Gradle** 的“在用”来自 `~/Work` 下 8 层以内的 `gradle-wrapper.properties`。隐藏目录也会查，只跳过 `.git` 和 `node_modules`。一个项目都没找到，或有一个看不懂（包括自定义发行包、rc 版、转义的键、带查询串的地址），`gradle-unused` 和 `gradle-in-use` 都整条跳过。放在 `~/Work` 以外、`node_modules` 里或通过链接引入的项目查不到；误清后 Gradle 会自动重新下载。

## 第 3 档　由你决定

| 规则 | 位置 | 处理对象 | 清了会怎样 |
|---|---|---|---|
| `claude-desktop-cache` | `Library/Application Support/Claude` | 网页缓存 | 下次打开慢一些；不影响登录和会话 |
| `tencent-docs-cache` | `Library/Application Support/DocsDesktop` | 网页缓存 | 同上，不动离线文档 |
| `tencent-docs-user-cache` | `Library/Application Support/TDAppDesktop/users/<纯数字账号>` | 网页缓存 | 同上 |
| `gradle-in-use` | `.gradle` | 在用版本的 `caches/<版本>`、`wrapper/dists/gradle-<版本>-*`、`daemon/<版本>`，以及 `caches` 下的 `modules-2`、`build-cache-1` | 首次编译要联网重新下载，慢很多 |
| `playwright-browsers` | `Library/Caches/ms-playwright` | `<已知浏览器>-<版本号>` | 不会自动恢复，要手动重装 |
| `puccinialin-toolchain` | `Library/Caches/puccinialin` | 子目录 | 下次构建重新下载，离线时无法重建 |
| `npx-cache` | `.npm/_npx` | 16 位哈希目录 | 下次启动 MCP 服务等工具时重新下载 |
| `baidu-update`、`ynote-update` | `Library/Application Support/Caches/<应用>-updater/pending` | `.zip`、`.dmg`、`.pkg` 文件 | 最多重新下载一次更新 |
| `gemini-update` | `Library/Caches/com.google.GeminiMacOS/Updates` | 同上 | 同上 |
| `shipit-*`（7 个应用） | `Library/Caches/<应用标识>.ShipIt` | `update.*` 目录 | 同上 |
| `agy-old` | `.local/bin` | 能启动的 `agy.<任意>.old`，有入口指向的除外 | 失去升级失败时的回退版本 |

- **网页缓存**只指 `Cache`、`Cache.noindex`、`Code Cache`、`GPUCache`、`DawnGraphiteCache`、`DawnWebGPUCache`、`GraphiteDawnCache`。`Service Worker`、`IndexedDB`、`Local Storage` 可能有离线数据，不碰。
- **网页缓存和更新包**要先退出对应应用；更新包还要求安装程序 `ShipIt` 没有在运行。
- `baidu-update`、`ynote-update`、`gemini-update` 在本机还没出现过真实样本。先只按文件名认常见安装包，没有核对过内容，界面上会注明；其他内容列为跳过，出现真实样本后再核对。
- **`shipit-*`** 共 7 条，写配置时用这里的规则 ID：

| 规则 | 应用 | 目录（`Library/Caches/` 下） |
|---|---|---|
| `shipit-claude` | Claude | `com.anthropic.claudefordesktop.ShipIt` |
| `shipit-baidu` | 百度网盘 | `com.baidu.BaiduNetdisk-mac.ShipIt` |
| `shipit-github` | GitHub Desktop | `com.github.GitHubClient.ShipIt` |
| `shipit-vscode` | VS Code | `com.microsoft.VSCode.ShipIt` |
| `shipit-tencent-docs` | 腾讯文档 | `com.tencent.mac.tdappdesktop.ShipIt` |
| `shipit-cursor` | Cursor | `com.todesktop.230313mzl4w4u92.ShipIt` |
| `shipit-ynote` | 有道云笔记 | `ynote-desktop.ShipIt` |

## 第 4 档　只看大小

| 规则 | 位置 | 为什么不清 | 怎么处理 |
|---|---|---|---|
| `claude-vm` | `Library/Application Support/Claude/vm_bundles` | 虚拟机的状态和文件 | 在 Claude 里管理 |
| `claude-sessions` | `.claude/projects` | 历史对话，找不回来 | 自行取舍 |
| `android-images` | `Library/Android/sdk/system-images` | 删文件会和 SDK 登记不一致 | Android Studio 的 SDK Manager |
| `android-avd` | `.android/avd` | 含模拟器里的数据 | Android Studio 的 Device Manager |
| `git-ai-data` | `.git-ai/internal` | 正在使用的数据库 | 用 git-ai 自己的命令 |
| `xiezuo-images` | `Library/Application Support/xiezuo/ImageCache` | 服务器上过期的图片找不回来 | 在应用设置里清 |
| `huggingface-models` | `.cache/huggingface/hub` | 重新下载很慢 | 按模型手动管理 |
| `lark-update` | `Library/Application Support/LarkShell/update` | 里面是更新器本身 | 不处理 |
| `google-updater-crx` | `Library/Application Support/Google/GoogleUpdater/crx_cache` | 多个 Google 应用共用 | 不处理 |
| `conda-pkgs` | `miniconda3/pkgs` | 硬链接多，实际释放远小于显示值 | `conda clean` |

## 永远不碰

**保留名单**（微信、Edge、Chrome、Codex、antigravity）和**禁区**（工作目录、文稿、密钥、邮件等）见方案 3.3 和 3.4 节，优先级高于以上所有规则。

## 你可以调整的

配置文件 `~/Library/Application Support/iCleaner/config.json` 只能让清理更保守：

```json
{
  "version": 1,
  "disabledRules": ["cursor-code-cache"],
  "keepLatest": { "claude-cli-versions": 3 },
  "minIdleHours": { "npx-cache": 168 },
  "keepPaths": ["~/Library/Caches/ms-playwright"]
}
```

写错、有重复字段、放宽，或写了对某条规则不起作用的设置时，整份配置视为无效，所有项目只能看不能清。
