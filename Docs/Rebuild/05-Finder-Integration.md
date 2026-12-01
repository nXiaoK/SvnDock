# Finder 集成

## 1. 目标与约束

- 角标和右键菜单在用户**没有打开主窗口**时也是对的。
- Finder 扩展保持最小：只读共享文件、画角标、建菜单、投递命令。不运行 svn，不写周期性文件，没有定时器。
- 只有主 App 一个进程执行 svn，也只有它消费命令。没有 Agent，没有认领、回执、隔离区。
- 当前分发方式是 ad-hoc 签名：没有 App Group。共享目录是 `~/Library/Application Support/SvnDock/Shared/`，
  扩展通过沙盒临时例外权利只读写 `Shared/`。定位逻辑集中在 `SvnDockShared.SharedLocation`，
  以后换成 App Group 只改这一处。

## 2. 主 App：后台常驻与刷新

- **后台常驻**（设置项，默认开）：关闭最后一个窗口后应用继续运行并隐藏 Dock 图标（激活策略切为 accessory）；
  从 Dock、Finder、菜单栏图标或 `svndock://` 重新打开窗口时恢复为普通应用。
- **登录时启动**（默认关）：通过设置开关使用 `SMAppService.mainApp`。首次运行询问由 M6a 实现。
- 首次呈现主窗口时显示一次可跳过的引导。注册登录项和打开扩展设置各自需要点击对应的按钮。
- **文件事件刷新**：对每个已登记的根目录建立 FSEvents 流（文件级事件，延迟 1 s）。
  - 忽略 `.svn/` 内除 `wc.db` 以外的事件；`wc.db` 变化表示有人在别处执行了 svn 命令，需要刷新。
  - 忽略落在已知“未纳管目录”或“已忽略目录”之下的事件（构建输出、依赖目录不会引起刷新）。
  - 防抖 1.5 s；持续有事件时同一工作副本两次刷新至少间隔 5 s；该工作副本有写操作时推迟到操作结束。
  - 刷新就是 `ChangesModel.refresh(reason: .fileEvents)`，与手动刷新同一条路径。
- 每次状态快照更新后写出该工作副本的角标快照并发送通知（§3）。

## 3. 共享文件

目录 `Shared/`（权限 0700，文件 0600）：

```
registry.json                     已登记的工作副本
badges/<working-copy-id>.json     每个工作副本一份角标快照
inbox/<request-id>.json           Finder 发给主 App 的命令
```

全部文件带 `schemaVersion`，用临时文件加 `rename` 原子替换。读取方遇到无法解码或版本更高的文件时忽略该文件。

### 3.1 登记表

```json
{ "schemaVersion": 2,
  "workingCopies": [ { "id": "UUID", "path": "/abs/path", "name": "显示名", "order": 0 } ] }
```

预览版仅在 `registry.json` 不存在时，从旧的 `../registered-roots.json`（schemaVersion 1）导入启用的项目。
正式版首次接管时，即使已有预览登记表也会合并。按路径去重，保留新表的现有条目，将遗漏的启用项目按旧顺序追加。
未设置显示名时使用目录名。旧 id 与新表的其他路径冲突时，为新增项分配 id。已停用项目的原始记录随旧表归档。
无法解码或版本更新的登记表保持原状，所需合并无法完成时暂停归档。

### 3.2 角标快照

```json
{ "schemaVersion": 3, "workingCopyID": "UUID", "root": "/abs/path", "generatedAt": "ISO-8601",
  "items": [ ["relative/path", "M"], ["relative/dir", "m"] ],
  "opaque": [ "relative/unversioned-or-ignored-dir" ] }
```

- `items` 只包含**有状态**的路径及其被聚合的上级目录。代码：`M` 已修改、`A` 新增、`D` 删除、`R` 替换、`C` 冲突、
  `?` 未纳管、`!` 缺失、`I` 已忽略；`c`、`m`、`u` 分别表示目录从子项得到的聚合冲突、修改和未纳管。
  直接状态优先；仅对无直接状态的上级（根目录用 `.`）使用聚合状态，优先级为冲突 > 修改类 > 未纳管。
- 仅换行符不同的文件默认**不写入** `items`（按未修改处理；设置可改）。
- `opaque` 是未纳管或已忽略的目录：其下的路径 svn 没有逐个报告，扩展不为它们显示任何角标。
- 可选字段 `directories` 标识已知的状态目录，供无 I/O 的菜单判断；`showsClean` 控制该快照是否显示干净对勾，缺省为开。
- 路径按字节序排序；嵌套登记的工作副本从上层快照中排除。
- 扩展的判定：路径在 `items` 中 → 对应角标；在某个 `opaque` 目录之下 → 无角标；其余位于根目录之下的路径 →
  “未修改”对勾（设置关闭时无角标）。
- 快照没有“过期变灰”。它表示最近一次已知状态；主 App 常驻并由文件事件驱动，所以它通常是当前状态。

### 3.3 通知

主 App 在登记表或任一角标快照变化后发送分布式通知，名称为 App Bundle ID 加 `.shared.changed`。
扩展收到后在后台队列重新读取变化的文件、构建不可变的内存索引，再整体替换；并对 Finder 已请求过角标的路径重新设置角标。
扩展启动时读取一次。没有轮询。

### 3.4 命令收件箱

```json
{ "schemaVersion": 2, "id": "UUID", "kind": "commit", "root": "/abs/path",
  "paths": ["/abs/path/a", "/abs/path/b"], "createdAt": "ISO-8601" }
```

- 扩展写入文件后打开 `svndock://command/<id>`；主 App 未运行时由系统启动它。
  预览期（M5）的 scheme 是 `svndock-preview`，与正式标识一起由构建配置决定（03-Architecture §8）；下文同。
- 主 App 收到 URL（或启动时扫描收件箱）后读取并**立即删除**该文件，然后校验：根目录已登记、路径都在根目录之下、
  创建时间在 5 分钟内、文件不超过 256 KiB。不通过则丢弃并在活动面板记一条说明。
- 命令只是“把用户带到对的地方”：除“更新”“刷新”“添加”外都不直接执行写操作，而是在主窗口里选中对应的工作副本和路径，
  打开相应界面（提交区、比较、历史、合并窗口、还原确认）。所有执行前校验由功能模型按当前真实状态重新进行。
  未出现在变更列表的干净路径在详情栏显示。提交保留现有勾选并聚焦说明；忽略需要确认。
  一次命令不能进入另一个已登记的工作副本或越过路径中的符号链接目录。
- `kind`：`open`、`refresh`、`update`、`commit`、`compare`、`history`、`add`、`revert`、`ignore`、`resolve`。
  `ignore` 可带 `ignoreBy`（`name` 或 `fileExtension`），省略时按名称。忽略规则由主 App 根据当前状态和路径生成。
- 选择过大（编码后超过 256 KiB）时扩展不写文件，改为打开 `svndock://open?root=<id>`，由用户在主窗口里选范围。

## 4. Finder 扩展

- `FIFinderSyncController.directoryURLs` = 全部已登记的根目录。
- `requestBadgeIdentifier(for:)`：查内存索引（O(1) 加一次有序前缀查找），立即设置角标。不做 I/O。
- 菜单同步构建，只读内存索引：
  - 首行（不可点）：`工作副本名 · 状态摘要`，摘要如“5 个变更”“2 个冲突”“没有更改”。
  - 动作按选择内容出现：提交…、更新、比较差异（单个已修改文件）、查看历史（单个已纳管项目）、还原…（有本地更改）、
    添加（未纳管）、忽略 ▸（未纳管）、解决冲突…（冲突）、在 SvnDock 中显示。
    同一工作副本的菜单保留“提交…”，所选范围没有已纳管项目的状态变化时该项不可用；“忽略”用于单项。
  - 选择跨越多个工作副本时只提供“在 SvnDock 中显示”。
- Finder 可能在跨进程重建菜单项时丢失 `representedObject`：沿用现有做法，用菜单项的 `tag` 与 `identifier`
  携带一次性令牌，在扩展内存里映射到这次菜单对应的不可变选择（有上限、会过期）。这部分逻辑从
  `Legacy/FinderExtension/FinderSync.swift` 移植并保留其测试。
- 角标图像：位图渲染的系统符号——对勾（未修改，绿）、铅笔（已修改，琥珀）、加号（新增，绿）、减号（删除，红）、
  警告（冲突，红）、问号（未纳管，灰）。与 02-Product-Design §14.1 的色相一致。
  替换使用铅笔，缺失使用减号，已忽略项不显示角标。没有可用快照时也不显示对勾。
- 扩展不记录路径到日志；只记录计数和错误类别。

## 5. 旧文件归档

主 App 首次以正式标识启动时，先合并旧登记表，再将共享目录上级（`~/Library/Application Support/SvnDock/`）中
下列旧条目以同卷重命名移入 `Legacy-0.5-backup/`。若名称已被占用，则使用 `Legacy-0.5-backup-2/` 等空闲名称。
仅处理下列顶层名称，保持旧文件及目录内容原样：

`badge-snapshot.json`、`badge-snapshot.lock`、`badge-snapshots/`、`command-queue/`、`command-app-inbox/`、
`command-processing/`、`command-receipts/`、`command-uncertain/`、`command-dead-letter/`、`command-failures/`、
`command-state.lock`、`consumer-locks/`、`operation-locks/`、`finder-badge-requests/`、`badge-refresh-dirty/`、
`app-working-copy-metadata-v1.json`、`CommitDrafts/`、`registered-roots.json`（合并成功之后）。

归档从已校验属主的目录描述符开始，逐项校验顶层条目的类型、属主和卷。既有备份和目标条目不得被覆盖。
符号链接不作为顶层条目移动，子目录整体移动，归档过程不读取其中的链接目标。
`State/legacy-0.5-archive.json` 记录进度，中途退出后续用同一备份目录，完成后不再访问旧条目。
结果按移入、跳过和失败的数量记入日志。有旧条目时在活动面板一次性显示备份目录，供维护者手工恢复。
预览标识不执行归档。使用临时目录测试目录占用、保留原始字节、链接及类型检查，以及启动后只执行一次。

## 6. 验收要点（M5）

- 主窗口关闭后，在外部编辑器修改夹具工作副本中的文件，3 秒内该工作副本的角标快照更新。
- 扩展在 60 秒空闲内对共享目录的写入次数为 0（用文件系统事件或目录修改时间验证）。
- `eol-noise` 夹具：实际变更及其上级目录保留，夹具自带的未纳管目录仍标为 `?`，
  快照不包含 1,970 个仅换行符不同的文件。
- 10 万条状态项的快照：生成 ≤ 300 ms，扩展解码并建索引 ≤ 300 ms，单次角标查询 ≤ 50 µs。
- 命令往返：写入收件箱并打开 URL 后，主窗口选中对应工作副本与路径，收件箱文件已删除；过期、越界、超大命令被丢弃并有记录。
- 旧文件归档只移动清单内的条目，验收见 §5。
