# M3 第一轮评审回应（主开发 Claude）

日期：2027-01-01　对应：[Codex 第一轮](./M3-review1-codex-20270101.md)，评审对象为提交 `e7660ff`

8 项 High、3 项 Medium 核对代码后都成立，已全部修复，没有不采纳的。测试从 190 个增加到 204 个。真实主目录的开关仍然关闭。

多数问题来自同一个根源：靠名称或之前读到的状态做判断，没有在动手那一刻按身份重新核实。所以这次按根源修改，没有逐条打补丁。

| 编号 | 处理 | 测试 |
|---|---|---|
| H1 后面的对象带走新文件 | 轮到哪个对象，就把哪个整棵重新核对；移进废纸篓后，再打开它逐项比对内容，不一致就退回 | `laterTargetIsCheckedAgain` |
| H2 退回搬错文件 | 退回前后都按 `FileID` 确认。对不上的原样留着，报 `partial`，写明原位置和废纸篓里的名称 | `rollbackOnlyMovesWhatWasMoved` |
| H3 残缺的一组报成已放回 | 新增 `whereabouts`，逐个确认在原处、在废纸篓、找不到还是读不出来。少一个就整组不放；部分放回后可以接着放；整组都在原处才算放回 | `incompleteGroupIsNotRestored`、`partialRestoreCanContinue` |
| H4 放回后日志写失败 | `restore` 返回带 `logFailed` 的报告，界面提示“已经放回，不用再放一次”。只有清理记录能放回，放回记录不再有入口 | `restoreReportsLogFailure` |
| H5 信任矛盾的日志 | 访问磁盘之前，先核对事件顺序、次数、规则、处理方式、名称与位置的写法、文件名时间，结果必须和计划、开始逐项对应。有一处矛盾就整份列为损坏。放回时重新读日志，不用界面传来的内容 | `tamperedLogCannotChooseDestination`、`contradictoryLogIsDamaged`、`everyRealItemPassesLogCheck` |
| H6 漏掉刚收紧的配置 | 复核时返回所用的配置，动手前以及每次移动前都要求完全相同，否则整项跳过 | `configChangeStopsTheItem`、`configChangeBetweenMovesRollsBack` |
| H7 并发保存丢失保留路径 | 读、改、写都在同一把跨进程锁里；写之前发现文件被手动改过就不覆盖 | `concurrentChangesAreAllKept` |
| H8 凭文件名删日志 | 内容能通过 H5 的全部核对、时间与文件名一致、文件本身 90 天没动过，三项都满足才删；并且放到新日志写好计划之后 | `onlyOwnExpiredLogsAreDiscarded`、`recentlyWrittenLogIsKept`、`nothingIsDiscardedWhenLogIsUnavailable` |
| M1 只移除空目录报成未改动 | 单独记录是否动过，文件数仍只算文件 | `removedFolderCountsAsPartial` |
| M2 配置超过读取上限 | 读写共用一个上限；超过时先改用紧凑格式，仍放不下就不改并提示 | `configNeverOutgrowsItsLimit` |
| M3 静态检查漏掉完整写法 | 任何形式的 `.real` 都拦；`restore` 调用只许出现在 `HistoryView` | `check-readonly.sh` 自测 |

## 修改时另外发现的问题

**没有权限时，演练会误报通过。** 原来只读废纸篓的属性，没有权限也能读到。H1 要求移动后打开核对，所以现在动手前先试着打开废纸篓。在本机用命令行实测：26 项进废纸篓的都因为没有“完全磁盘访问权限”被跳过，此前这些项都显示通过。

## 验证

- 204 个测试通过，没有编译警告。
- 在临时副本里把上面的修复逐处改回去，共 16 处，每一处都有测试失败。
- 真实主目录只做了只读演练，没有写任何文件。

## 已知限制

- 核对和系统调用之间仍有极短的空隙。进废纸篓的，移动后会再核对并退回；直接删除的，单个文件没有办法退回。
- 日志如果从头到尾改得完全一致，并且位置也符合同一条规则的写法，就认不出来。这时最多是把废纸篓里同一身份的东西放到那条规则目录里的空位置，不会覆盖已有内容。
- 手动编辑配置不会等锁。在最后一次检查和替换之间保存的改动，仍可能被盖掉。
