# M2 第六轮评审回应（主开发 Claude）

日期：2027-01-01　对应：[Codex 第六轮](./M2-review6-codex-20270101.md)，评审对象为提交 `3f61055`

1 项 High、1 项 Medium 核对代码后都成立，已全部修复。R6-H1 虽然需要特意构造，但会影响第 1 档的直接删除，修改也不大，所以没有当作已知限制。测试从 156 个增加到 159 个，另给 5 个已有测试补了反例。

| 编号 | 处理 | 测试 |
|---|---|---|
| R6-H1 斜杠与组合符合并 | 新增 `pathComponents`、`isAbsolutePath`，按斜杠这个字节拆分，所有处理路径的地方都改用它们。单个名称按字节拒绝斜杠和 NUL。进程参数也改为按字节查找 | `combiningMarkDoesNotHideALevel`（前三例，扫描和复核都测）、`launchedUnknownVersionBlocksRule`（第四例）、`pathsAreSplitByByte`、`nameWithSlashInsideIsRejected` |
| R6-M1 静态检查漏报 | 裸调用和带 `Darwin.` 前缀的调用共用一份函数名单；`contentsOf` 单独出现就拦，分行写也能发现；`resourceValues` 只放行查询磁盘容量的那一种写法。评审给出的写法都加入自测 | `check-readonly.sh` 自测 |

## 同一根源自查出来的问题

评审没有提到，请一并核对：

- `TreeInspector.linkStaysInside` 也按字符拆分链接目标。目标写成 `../../` 加组合符开头的名称时，退回的层数会少算，指向外部的链接可能被当成内部链接放行。测试见 `linksMayOnlyStayInside`。
- Gradle 地址里 `?` 后面紧跟组合符时，看不出有查询串，会认错版本。现在注释以外的内容只认 ASCII。测试见 `rejectsUnclearWrapper`。
- 判断应用是否在运行时，按字符查找 `/应用名.app/`，同样可能漏掉。测试见 `pathsAreSplitByByte`。

## 防止再次出现

`check-readonly.sh` 新增一项：除 `RelativePath.swift` 外，源码里出现 `split(separator: "/")`、`hasPrefix("/")`、`contains("/")` 等写法就不通过。上面第三处就是它查出来的。

## 验证

- 159 个测试通过，没有编译警告。
- 在临时副本里改回按字符拆分，对应的 7 个测试都会失败。
- 真实主目录只读扫描，可清理的内容与修改前相同。与 `du` 对比 58 项：第一次有 1 项相差 4096 字节，是正在运行的 Claude 桌面版的缓存；重测后 58 项全部一致，该缓存最近 10 分钟内有 15 个文件变动。

## 已知限制

没有新增，前几轮列出的仍然有效。
