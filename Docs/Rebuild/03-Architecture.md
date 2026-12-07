# 架构

## 1. 目录与模块

```
Package.swift                 一个根包，全部库目标与测试目标
Sources/
  CompareKit/                 纯 Swift 文本比较与三方合并（仅 Foundation）
  SvnKit/                     SVN 引擎：进程、命令、解析、用例、类型化错误、日志
  SvnDockShared/              App 与 Finder 扩展共用的文件格式（Foundation 与系统低层 API）
  SvnDockFinderSupport/       Finder 的内存索引、角标渲染、菜单和命令投递
  SvnDockFeatures/            功能模型（@MainActor @Observable），不含视图
  SvnDockUI/                  SwiftUI 与 AppKit 视图、设计系统
Tests/
  TestSupport/                夹具沙盒、临时目录、svn 私有配置、窗口快照工具
  CompareKitTests/ SvnKitTests/ SvnDockSharedTests/ SvnDockFeaturesTests/ SvnDockUITests/
App/
  SvnDock/                    应用目标：@main、Scene、菜单命令、Info.plist、Assets
  FinderExtension/            Finder Sync 扩展目标（M5）
project.yml                   XcodeGen：M0 仅应用壳，M5 加入扩展；业务目标链接根包产品
Scripts/                      build.sh、test.sh、package.sh、fixtures/
Docs/
```

依赖方向（由 `Package.swift` 的目标依赖强制，不得增加其它边）：

```
App ──► SvnDockUI ──► SvnDockFeatures ──► SvnKit
                          │      │
                          │      └────────► CompareKit
                          └───────────────► SvnDockShared ◄── SvnDockFinderSupport ◄── FinderExtension
SvnDockUI ──► CompareKit        （只为比较画布使用其值类型）
```

- `SvnDockUI` 不依赖 `SvnKit`。界面需要的数据由 `SvnDockFeatures` 以自己的值类型给出。
- `SvnKit` 与 `CompareKit` 互不依赖。
- Finder 扩展只负责系统回调和服务适配，并从 `SvnDockShared` 读取构建标识与共享路径。
  支持库只依赖 `SvnDockShared`，可用 SwiftPM 独立测试。
- 模块内不设“门面”类型。跨模块只通过公开的值类型、协议和少量入口类型交互。

## 2. CompareKit

见 04-Compare-and-Merge。对外类型：`TextDocument`、`CompareOptions`、`LineDiff`、`InlineDiff`、
`SideBySideLayout`、`UnifiedLayout`、`ThreeWayMerge`、`MergeDocument`。

## 3. SvnKit

### 3.1 分层

| 层 | 类型 | 来源 |
| --- | --- | --- |
| 进程 | `ProcessRunner`、`ProcessInvocation`、`ProcessResult` | 沿用旧 Core |
| 命令 | `SVNCommandBuilder`、`SVNExecutableLocator`（增加版本检测，要求 ≥ 1.10） | 沿用并清理 |
| 解析 | `SVNXMLParser`、`UnifiedDiffParser`、进度行解析 | 沿用 |
| 客户端 | `SvnClient`：一条命令一个方法，返回类型化模型或抛出 `SvnError` | 新写 |
| 用例 | `WorkingCopyEngine`（actor，每个工作副本一个）：车道、身份校验、组合多条命令的业务动作 | 新写，移植旧服务逻辑 |

删除：`FinderCommandQueueCoordinator`、`FinderSharedContracts`、`FinderBadge*`、`CrossProcessWorkingCopyLock`、
`WorkingCopyOperationScheduler`、`SVNExternalMerge`（其中原子写回与元数据保留的做法移入 `SafeFileWriter`）。

### 3.2 用例接口（节选）

```swift
public actor WorkingCopyEngine {
    public init(root: URL, id: WorkingCopyID, client: SvnClient)

    // 读车道（可并发）
    public func info() async throws -> WorkingCopyInfo
    public func status(includeIgnored: Bool = false) async throws -> StatusSnapshot
    public func classify(_ paths: [RelativePath]) async throws -> [RelativePath: ChangeNature]
    public func baseContent(of path: RelativePath) async throws -> Data            // svn cat -r BASE
    public func content(of target: RepositoryTarget) async throws -> Data          // svn cat URL@REV
    public func rawDiff(of path: RelativePath) async throws -> Data                // 属性差异与“复制补丁”
    public func incoming() async throws -> IncomingSummary                         // svn status -u
    public func log(_ query: LogQuery) async throws -> LogPage
    public func revision(_ number: Int) async throws -> RevisionDetail
    public func blame(of path: RelativePath, at revision: RevisionSpec) async throws -> [BlameLine]
    public func conflict(at path: RelativePath) async throws -> ConflictDescription

    // 写车道（独占）
    public func commit(_ request: CommitRequest, events: @Sendable (TransferEvent) -> Void) async -> CommitOutcome
    public func verifyUncertainCommit(_ request: CommitRequest, since base: Int) async -> CommitVerification
    public func update(to revision: RevisionSpec, events: @Sendable (TransferEvent) -> Void) async throws -> UpdateResult
    public func relocate(to address: URL, expecting currentAddress: URL? = nil) async throws
    public func add(_ paths: [RelativePath]) async throws
    public func scheduleDelete(_ paths: [RelativePath]) async throws
    public func revert(_ plan: RevertPlan) async throws
    public func revertHunk(_ edit: WorkingFileEdit) async throws -> UndoToken
    public func ignore(_ rule: IgnoreRule) async throws
    public func resolve(_ resolution: ConflictResolution) async throws
    public func reverseMerge(revision: Int) async throws -> UpdateResult
    public func cleanup() async throws
}
```

- `RelativePath` 包装工作副本内的相对路径，保留 svn 报告的原始拼写（不做 Unicode 规范化、不经 `URL` 转换）。
- 文件内容与原始补丁的读取结果使用 `Data`；需要展示文件正文时由 `SvnDockFeatures` 使用 `CompareKit.TextDocument` 解码。
- 所有写用例在获得写车道后**重新读取并校验**相关路径的状态，再执行；校验失败抛出 `SvnError.changedOnDisk`。
- 旧服务层（Git 历史中的 `Legacy/SvnDockApp/Store/CoreSvnDockService.swift`）的业务规则已移植并带上测试：
  按 `--depth empty` 提交所选节点及其必要的新增上级；显式选择的目录行按 `empty` 深度还原，
  缺失或已删除的目录递归还原；缺失的已纳管项目标记删除；缺失的新增记录清理；`svn:ignore` 经标准输入写入；
  提交说明和支持字符转换的 SVN 内置文本属性带 `--encoding UTF-8`，自定义属性直接传 UTF-8 字节
  （svn 对自定义属性使用 `--encoding` 返回 E200007）；差异固定 `-x -u` 不受用户配置影响；上游已删除路径的历史回退到 BASE。

### 3.3 车道

每个 `WorkingCopyEngine` 有一个读写车道：多个读可并发（上限 4），写独占，写等待进行中的读结束，
写期间新来的读排队。车道用续体队列实现，不用轮询。读用例可取消；写用例的取消只终止子进程并如实报告结果。
不同工作副本之间没有任何互斥。进程内只有 SvnDock 自己执行 svn，不再有跨进程锁。
引擎用工作副本根目录的文件系统身份、仓库 UUID 和检出地址确认登记目标。传入摘要包含文件及实际属性变更，
略过 svn 因子项增删而附带标记但自身没有属性变更的父目录。

### 3.4 变更分类

```swift
public enum ChangeNature: Sendable, Codable, Equatable {
    case content                     // 存在内容差异
    case whitespaceOnly              // 忽略空白后相同
    case lineEndingsOnly             // 忽略行尾符后相同
    case propertiesOnly
    case unknown                     // 无法判定：按 content 处理
}
```

- 输入：状态为“已修改”的普通文件（非符号链接、非二进制、无冲突）。其它项目不需要分类。
- 方法：按 400 个路径一批执行 `svn diff --internal-diff -x "-u --ignore-eol-style" --depth empty -- <paths>`，
  输出里出现（且带文本块）的文件是 `content` 候选；没有出现的是 `lineEndingsOnly`。
  对候选再按批执行一次带 `-w` 的 diff 区分 `whitespaceOnly`。永远传显式文件列表。一次分类最多并发三个批次，
  批次共用一次读租约，占用对应数量的读许可，为同一工作副本的其它读取保留一个许可。
- 缓存：键为（相对路径、文件大小、修改时间、inode、BASE 修订），值为 `ChangeNature`，随工作副本状态一起落盘。
  刷新时只对键变化的文件重新分类。分类以一次已观测的状态为准，先读状态再分类；重启后先刷新状态以校验 BASE，
  命中已有分类的文件无需再执行 diff。属性改动始终保留为实际变更，无法判定的结果不会写入缓存。
- 预算：夹具 `eol-noise`（1,974 个已修改文件）冷启动分类 ≤ 3 s；命中缓存时不启动任何进程。

### 3.5 错误

```swift
public struct SvnError: Error, Sendable {
    public enum Kind: Sendable, Equatable {
        case outOfDate, conflicted, authenticationRequired, authenticationFailed, forbidden
        case certificateUntrusted, network, timeout, workingCopyLocked, hookRejected
        case lockedByOther, notAWorkingCopy, pathNotFound, changedOnDisk
        case executableMissing, unsupportedVersion, cancelled, other
    }
    public let kind: Kind
    public let codes: [Int]            // 例如 [155011, 160028]
    public let paths: [RelativePath]
    public let detail: String          // svn 的原始消息（已去除凭据），仅用于“详情”
    public let invocationID: UUID
}
```

`Kind` 由 stderr 中的 `E\d{6}` 错误码映射得到，不匹配本地化文字。映射表集中在一个文件里并有测试，至少覆盖：
155011/160028/170004（过期）、155015（冲突）、170001/215004（认证）、170013/175002/000060/000061（网络）、
230001（证书）、155004/155037（锁定或需清理）、165001（钩子）、160035/160037/195022（他人锁定）、155007（非工作副本）。

提交结果：

```swift
public enum CommitOutcome: Sendable {
    case committed(revision: Int)
    case failed(SvnError)                 // 确定没有提交
    case uncertain(SvnError)              // svn 已输出“Committing transaction...”之后中断
}
public enum CommitVerification: Sendable { case committed(revision: Int), notCommitted, unknown }
```

发起提交前记录仓库 HEAD 和实际发送路径。核对时比对后续修订的作者、说明和完整路径集合；
无法确定作者或存在多个符合条件的修订时返回 `unknown`。

### 3.6 凭据

- 仓库地址迁移在工作副本写车道执行。通过本地信息读取原仓库 UUID 和检出目录，通过新地址检查 UUID 与仓库相对路径，
  再以两个仓库根地址执行 `svn relocate --ignore-externals`。从磁盘核对迁移结果后更新已验证的 URL 身份。
  迁移的网络调用和登录恢复按新地址选择凭据。
- 默认不传任何凭据，也不指定 `--config-dir`。正式版与命令行共用 `~/.subversion`，沿用缓存的登录、证书、
  auto-props、全局忽略和代理设置。证书指引同样使用默认配置。
- 登录：`svn info <仓库根> --username <u> --password-from-stdin --non-interactive`。
  选择“记住”时由 svn 写入钥匙串和 `~/.subversion/auth`，并禁止 svn 回退到明文密码文件；不记住时加 `--no-auth-cache`，
  并把凭据放进内存中的 `SessionCredentialStore`，此后对该仓库的网络命令都带 `--username` 与 `--password-from-stdin`。
- 因为标准输入要留给密码，提交说明改为写入权限 0600 的私有临时文件并用 `--file` 传入，命令结束即删除。
- 密码不出现在参数、环境变量、日志和任何持久化文件里。
- 测试注入私有的 `--config-dir`，用 `svnserve` 加密码库在本机随机端口上跑真实认证，并用
  `--config-option config:auth:password-stores=` 禁用钥匙串，保证不写入用户钥匙串。

### 3.7 日志

`SvnLog` 协议，默认实现同时写入 `os.Logger`（subsystem `com.svndock.app`，category `svn`）、内存环形缓冲
（最近 500 条，供活动面板）和滚动日志文件（App 数据目录下的 `State/Logs/svn.log`，单文件 2 MiB，保留 5 个）。
每条记录：调用编号、工作副本编号、子命令与参数（URL 中的用户信息被剥离，文件列表超过 5 个时只记数量）、
开始时间、耗时、退出码、错误码。测试中日志目录由沙盒注入。
活动以操作编号关联并发调用，保留命令和脱敏诊断尾部。只收集元数据命令的标准输出尾部，不从 `cat`、
`diff` 或属性值读取中收集标准输出。
网络命令默认在 60 秒到期时终止子进程，返回 `timeout`；测试可注入更短的期限。

## 4. SvnDockShared

见 05-Finder-Integration。提供：共享目录定位、登记表、角标快照、命令收件箱、旧文件清理。没有锁、回执和认领。

## 5. SvnDockFeatures

### 5.1 模型

```
AppModel
├─ workingCopies: [WorkingCopyModel]        顺序即侧栏顺序
├─ selectedID
├─ activity: ActivityCenter
├─ credentials: CredentialsCoordinator
└─ preferences: Preferences

WorkingCopyModel                             每个工作副本一个，存活整个应用周期
├─ identity / info / mode(.changes | .history)
├─ changes: ChangesModel
│    ├─ snapshot、classification、sections（由前两者派生）
│    ├─ selection: Set<RelativePath>、expandedSections、viewOptions、filter
│    ├─ draft: CommitDraft（message、excluded、includedNoise、keepRepositoryLineEndings）
│    └─ detail: .overview | .compare(CompareModel) | .multiple | .updateResult(UpdateResult) | .conflict
├─ history: HistoryModel（scope、pages、search、selection、RevisionDetailModel）
├─ conflict: ConflictModel；merge: MergeModel（独立解决窗口，保留上个文本布局直到下个结果可用）
├─ operation: OperationState?                当前写操作及进度
├─ incoming: IncomingState
└─ issues: [Issue]                           非模态错误
```

- 全部模型是 `@MainActor @Observable final class`。模型只依赖窄协议（每个 1–6 个方法，如 `StatusReading`、
  `ChangeClassifying`、`ContentReading`、`Committing`、`Updating`、`HistoryReading`），由 `WorkingCopyEngine` 的
  适配器实现；测试用内存替身实现同样的协议。不允许带“不支持”默认实现的大协议。
- 模型之间只沿上图自上而下持有。子模型需要上层配合时通过初始化时注入的闭包或协议，不反向持有上层对象。
- 界面数据类型（`ChangeRow`、`SectionModel`、`RevisionRow`、`IssueBanner` 等）在本模块定义，是纯值类型。

### 5.2 并发约定

- 耗时工作放在 `nonisolated` 异步函数或引擎 actor 里；回到主线程只做一次小的状态替换。
- “后到优先”的加载统一使用 `LatestTask`（取消上一个任务，丢弃过期结果），不手写世代号。
- 没有全局忙碌标志。可用性由（工作副本、操作类型）决定：读永远可用；写只受同一工作副本上的写阻塞。
- 防抖只有三处：草稿保存 400 ms、文件筛选 150 ms、文件事件 1.5 s。

### 5.3 刷新

`ChangesModel.refresh(reason:)`：读状态 → 按路径与旧快照合并 → 对键变化的已修改文件分类 → 发布。

- 合并后保留选择（按路径）、展开状态和滚动锚点；选中的路径消失时详情回到概览。
- 正在显示的比较只在该文件的指纹变化时重新加载，并保持第一可见行。
- 触发：启动、切到某个工作副本且其数据超过 15 s、⌘R、应用激活、每次写操作之后、（M5）文件事件。
- 启动：读登记表 → 用落盘的快照立即建好全部 `WorkingCopyModel` → 并发刷新（同时最多 3 个）
  → 并发检查服务器（同时最多 3 个，只读）。
- 更新：先在读车道把目标固定为修订号并读取 `BASE` 到该修订的差异路径（`planUpdate`）。差异为空且本地没有
  缺失或不完整的项目时，更新不改动任何文件，因此不克隆操作前快照、活动记录不提供“恢复”；
  其余情况（包括读不到差异）照常先克隆快照。更新沿用同一份计划，不重复请求。

### 5.4 持久化

| 内容 | 位置 | 格式 |
| --- | --- | --- |
| 登记表、角标、收件箱 | `~/Library/Application Support/SvnDock/Shared/` | 见 05 |
| 每个工作副本的状态快照、分类缓存、草稿、界面状态 | `…/SvnDock/State/<id>.json` | 带 `schemaVersion` 的 JSON，原子写；无法解码时丢弃并重建 |
| 活动记录（最近 50 条） | `…/SvnDock/State/activity.json` | 同上 |
| 更新结果比较 | `…/SvnDock/State/update-results/<id>/` | 更新前后的本地文件快照与索引，跟随活动记录保留；诊断不包含文件内容 |
| 换行符保持日志 | `…/SvnDock/State/eol-journal/` | 见 §7 |
| 预览期比较偏好与分栏位置 | `…/SvnDock/State/comparison.json` 和 `State/window.json` | 原子写 JSON |
| 通用、Finder、提交和 SVN 偏好 | `…/SvnDock/State/workspace.json` | 带 `schemaVersion` 的 JSON，原子写；登录项状态由系统提供 |
| 日志 | 预览期（含 M5）`…/SvnDock/State/Logs/` | 文本 |

所有路径来自注入的 `AppPaths`。A3 在 `SvnDockShared` 中建立路径值类型，供测试沙盒注入；
引擎只接收自己需要的目录。测试必须注入临时目录；在测试进程里使用默认路径会触发断言失败。

迁移：首次启动读取旧的 `registered-roots.json`（7 个工作副本的 id、路径、显示名）写入新登记表；
旧草稿和旧缓存不迁移。旧共享文件的清理见 05。

更新到最新修订时先取得本次的目标修订号。用 SVN 在同一目标修订上预判路径，在同一次写车道中保存更新前内容，
再按更新的实际通知保存更新后内容。旧的比较可离线重新打开；无法捕获的路径显示没有可比较的内容。

## 6. SvnDockUI

- `DesignSystem/`：颜色、字体、尺寸令牌和 02-Product-Design §14.3 列出的组件。
- 主窗口：`NavigationSplitView`；侧栏用 `List(selection:)`；变更列表和修订文件列表用包装的 `NSOutlineView`
  （虚拟化、原生键盘与选择、行内复选框），行视图只接收值类型；修订列表可用 `List` 或 `NSTableView`。
  变更投影的不可变节点和按路径索引在后台生成，直接作为 AppKit 的列表项。刷新和筛选复用原生列表；
  展开和滚动通过路径索引恢复位置，只为可见区域创建行单元格。
- 比较与合并画布：AppKit 实现的 `AlignedTextGridView`（见 04 §4），用 `NSViewRepresentable` 包装。
- 视图只读取功能模型的属性并调用其方法；不创建 `Task` 去调用引擎，不持有业务状态。
- 布局不使用包住整个内容的 `GeometryReader`；需要尺寸的地方局部读取。

## 7. 保持仓库换行符

目的：当工作文件整体换了行尾符（例如被 Git 写成 LF，而仓库是 CRLF）又有真实修改时，提交只带内容差异，
不把整个文件的行尾符改掉。提交后本地文件恢复原样。

适用条件（逐文件，全部满足才处理，否则照常提交并在提交区提示）：普通文本文件；有 BASE；未设置 `svn:eol-style`；
BASE 的行尾符全部是同一种 X；工作文件的行尾符全部是另一种 Y；把工作文件按 Y→X 转换后再按 X→Y 转回，字节与原文件相同。

步骤（在写车道内）：

1. 读取工作文件字节 W，计算 W′（Y→X）。
2. 写日志项 `eol-journal/<uuid>.json`：路径、W 的备份文件位置、`sha256(W)`、`sha256(W′)`；`fsync`。
3. 用同目录临时文件加 `rename` 把工作文件原子替换为 W′（保留权限与扩展属性）。
4. 执行提交。
5. 无论成功失败：若工作文件的 `sha256` 仍等于 `sha256(W′)`，原子替换回 W；否则不覆盖，生成一条问题
   （“文件在提交期间被修改”）并保留备份。
6. 删除日志项与备份。

启动时调用引擎的 `recoverLineEndings()`，按第 5 步恢复并获得供界面展示的结果。
已被外部改写的文件保留当前字节和备份。提交后这些文件重新成为“仅换行符不同”，这是预期结果。

“恢复为仓库换行符…”只对 `lineEndingsOnly` 的文件提供：在写车道内重新分类确认后执行 `svn revert`。

## 8. 构建与打包

- 版本号基线在 `project.yml` 定义：`MARKETING_VERSION`（预览期间 0.9.x，正式版从 1.0.0 开始），构建号取 `git rev-list --count HEAD`。发布时由 `Scripts/release-version.sh` 取最新 `v*` 标签的下一个补丁号；若 `MARKETING_VERSION` 更新，则使用它。
- `Scripts/build.sh`：`xcodegen generate` 后 `xcodebuild`（Release，`CODE_SIGN_STYLE=Manual`、`CODE_SIGN_IDENTITY=-`、
  Hardened Runtime）。应用产物位于 `.build/app/Build/Products/Release/SvnDock.app`，CI 和打包脚本读取构建的最后一行获取路径。
  应用不带 App Group 权利；扩展使用沙盒加
  `com.apple.security.temporary-exception.files.home-relative-path.read-write = /Library/Application Support/SvnDock/Shared/`。
  Release 构建不得带 `get-task-allow`。构建在隔离环境中运行，禁止 Launch Services 登记与执行策略例外。
  本地包清单和 Swift 宏均继承脚本的外层沙盒，由脚本关闭工具链的嵌套沙盒。
  若 Xcode 把唯一受到阻止的登记步骤报告为错误，脚本在核验产物签名和内嵌修订后仍输出构建路径。
- `Scripts/package.sh`：只从干净的已提交源码构建，输出 `dist/SvnDock-<version>-<rev>-<arch>/`
  （`SvnDock.app`、`ditto` 生成的 ZIP、`SHA256SUMS`、`package.json`），并校验架构、签名、内嵌修订号、解压后的签名。
  不安装、不覆盖已有包。
- `Scripts/test.sh`：设置 `DEVELOPER_DIR`（Xcode 27.2）后运行普通测试与隔离验证轮次；这是本机和 CI 唯一的测试入口。
- `--self-check` 打印 App 版本、构建号、Finder 扩展是否已内嵌与检测到的 svn 可执行路径，不启动 svn、窗口或共享存储。
- 标识分两个阶段。**预览期（M1–M6a）**：Bundle ID 为 `com.svndock.app.preview`，显示名称“SvnDock Preview”。
  App 标识、scheme、分期和显示名称由 `Config/Identity.xcconfig` 统一提供，扩展标识和通知名从 App 标识派生。
  M1–M4 不声明任何 URL scheme，不内嵌 Finder 扩展。M5 和 M6a 的预览版内嵌 Finder 扩展 `com.svndock.app.preview.finder`，
  并声明 URL scheme `svndock-preview`。这些标识都与旧版本不同，系统不会用它们替换维护者已安装的 0.5.0 的扩展，
  也不会抢走 `svndock://`；预览版的扩展由维护者在系统设置里手动启用来试用。
  预览版只读取旧的 `registered-roots.json`，自己的数据只写入 `Shared/` 与 `State/`，不执行 05 §5 的旧文件清理。
  预览版为 svn 提供 `State/svn-config/`（README 决定 7），单独记录到 `State/Logs/`，通过 `State/window.json` 记忆分栏而禁用系统窗口恢复。
  **M6b 切换**：维护者已批准恢复 `com.svndock.app`、`com.svndock.app.finder`、URL scheme `svndock` 和显示名称
  “SvnDock”，分期为 `production`。校验脚本要求正式标识，并拒绝预览标识。正式产物只在阻止 Launch Services
  登记的隔离环境中构建和运行 `--self-check`。系统中的切换和旧文件接管由维护者安装并启动正式包触发。
  正式版不指定私有 SVN 配置目录，沿用 svn 的命令行配置（见 §3.6）。测试始终注入临时配置目录。
- 删除：`build-local-signed-app.sh`、`build-release-app.sh`、`package-dist.sh`、`test-app-regressions.sh`、
  `test-finder-regressions.sh`、`check-test-registration.py` 及其辅助脚本；同步更新 `AGENTS.md` 中的脚本名。
- CI（`.github/workflows/ci.yml`）：使用带 Xcode 27.2 的 runner；触发于 `main`、`rebuild/**` 的 push 和 PR；
  步骤为 Release 测试、构建、签名校验和隔离自检。每次推送到 `main`（仅改文档的除外）触发 `.github/workflows/release.yml`，使用同一种 runner
  执行 `Scripts/test.sh -c release` 和以下一个补丁号构建的 `Scripts/package.sh`，创建该版本标签并将 ZIP、校验和与包清单上传到发行页。
- 应用更新由 `SvnDockFeatures` 通过 `nXiaoK/SvnDock` 的公开 GitHub Releases 最新版链接按需查询，请求不包含 SVN 地址、路径或凭据。
  使用正式版标签和 `package.json` 判断版本、架构和最低系统版本，使用该标签下的 `SHA256SUMS` 核对 ZIP。网络会话仅接受 GitHub 的 HTTPS 发行服务。
  压缩包由系统保存面板交付给用户。应用的安装和替换遵循现有的 ad-hoc 分发流程。

## 9. 测试

| 层 | 内容 |
| --- | --- |
| CompareKit | 纯单元测试；随机性质测试（固定种子）；性能预算 |
| SvnKit | 解析器单元测试；对夹具仓库的真实 svn 集成测试（每个测试在临时目录生成自己的仓库） |
| SvnDockShared | 格式往返、容错、登记表合并、旧文件归档 |
| SvnDockFeatures | 用内存替身的模型测试；少量接真实引擎与夹具的端到端测试 |
| SvnDockUI | 界面快照（见下）与结构断言 |

- 测试框架：新测试可用 Swift Testing 或 XCTest，旧 Core 测试保持 XCTest；一个 `Scripts/test.sh` 全部运行。
- 隔离：`TestSupport.Sandbox` 提供临时根目录、`AppPaths`、私有 `svn --config-dir`；测试不依赖执行顺序，
  不依赖真实时间之外的等待（需要等待时等待事件，不轮询）。`Scripts/test.sh` 用 macOS 沙盒拒绝测试及
  其子进程访问真实应用数据、偏好、svn 配置和钥匙串，并用临时探针自检读写拦截，避免检查真实文件本身。
- 夹具：`Scripts/fixtures/make-fixtures.py` 的场景是验收基准；`TestSupport` 提供同名的 Swift 入口
  （可直接调用脚本或用 Swift 重写，但必须产生相同的 `expected.json` 语义）。
- **界面快照**：`TestSupport.WindowSnapshot` 在测试进程里创建离屏 `NSWindow`（内容为真实视图加真实模型，
  数据来自夹具），等待模型就绪事件后用 `CGWindowListCreateImage` 抓取窗口本身，写入
  `.build/snapshots/<里程碑>/<名称>-<light|dark>.png`。每个界面切片规定必须产出的快照。
  快照测试同时做结构断言（例如并排两栏的行数相等、第 i 行的纵坐标一致、文本容器不裁切）。
  带底色的横幅另做像素断言：底色止于所在栏的边缘，内部没有杂线。
- 普通测试轮次记录耗时，隔离轮次为每个基准启动独立进程、串行执行并断言预算。
  基准只在连续三个全新进程都超出时长预算时判失败：被测代码造成的停顿在每个进程里都会重现，
  运行器的调度噪声不会。除时长预算之外的断言失败不重试。比较打开和行比较耗时预算使用 Apple Silicon 的
  Release 构建。可用 `Scripts/test.sh --performance --filter <名称>` 单独重测。
  变更列表基准在不分配屏幕缓冲的原生窗口挂载真实变更窗格，完成启动刷新和布局后开始计时。
  比较基准在独立测试进程的定宽原生窗口中直接挂载产品使用的 AppKit 对齐文本网格，并通过变更模型切换夹具文件。
  测试窗口延迟创建屏幕缓冲，不触发显示刷新。测试调用产品的网格安装路径，计时止于布局完成事件。
  同一个窗口随后启用缩放并做结构断言。
  列表刷新交互和完整主窗口快照由单独的窗口测试验证。10 万条合成状态的基准同时记录 AppKit 列表总耗时，
  并对更新数据源、展开时的项目访问、可见单元格创建等第一方工作单独计时。
  历史基准为列表窗格和详情窗格各用一个宿主（与主窗口的分栏一致），断言翻页和读取修订期间的主线程停顿，
  并断言切换修订后比较网格与文件列表仍是同一组原生视图。详情视图的首次构建和切换耗时只记录、不断言：
  CI 运行器合成 SwiftUI 界面的耗时是开发机的 3–6 倍，无法代表目标硬件。
  合并基准在不分配屏幕缓冲的窗口上调用产品模型与 AppKit 网格，断言打开和做出一个决定时把排版装入网格的主线程耗时，
  并断言做出决定后三栏保持显示、仍是同一组原生视图。整段主线程停顿还包含系统的滚动条与控件动画：
  在测试宿主里，主线程忙碌采样约四成花在这些动画的显示链接向窗口服务器查询显示状态上。它不是产品代码的工作，
  所以只记录；完整窗口的 SwiftUI 合成耗时同样只记录。
  文件事件到角标快照的 3 秒预算在隔离轮次断言：事件延迟与防抖在任何机器上都占去 2.5 秒，
  并行轮次负载下只确认更新到达。夹具用的 svnserve 启动不是计时检查，等待上限为 60 秒。
  M2 的写操作快照按测试和外观分别使用独立进程，并核对每个用例的结束报告。
  macOS 26 的离屏测试宿主在同一进程关闭多个含原生文字输入和菜单的窗口后，可能在后续用例期间提前退出。
- 默认 Debug 和 Release 测试先构建一次，隔离用例直接交给固定 Xcode 的 SwiftPM 测试宿主，复用已构建的测试 bundle。
  浅色和深色快照分别在新进程、不同夹具中生成。原生合并编辑器的两种外观先后运行，其余快照可配对并行。
  宿主退出或缺少通过报告时，脚本打印用例名称和外观。60 秒的 Finder 空闲检查与快照阶段重叠，计时基准保持单独串行。
  M6b 首次优化后的本机 arm64 Release 实测为普通轮次 78 秒、性能基准 84 秒、离屏快照与空闲检查 308 秒，合计约 471 秒。
  优化前最后一项测试在约 900 秒完成，其中首次编译约 67 秒。两轮均覆盖 219 个具名测试。
  文件事件测试保留有时长断言的轮次，省去同一行为的重复执行。校验新鲜缓存切换的完整夹具测试先等待历史页加载，
  再在独立进程里核对已缓存视图之间的切换未启动新命令。远端 CI 的 25 分钟目标待推送后实测。

| 场景 | 预算 |
| --- | --- |
| 启动到侧栏显示全部工作副本的缓存计数 | ≤ 300 ms |
| 2,000 个已修改文件：冷启动刷新加分类 | ≤ 4 s；命中缓存 ≤ 1 s |
| 刷新期间主线程单次停顿 | ≤ 50 ms |
| 打开 2,000 行文件的比较（内容已读到） | ≤ 50 ms |
| 打开、处理 2,000 行、20 个冲突块的合并文档：每次把新排版装入原生网格的主线程耗时 | ≤ 50 ms |
| 50,000 行、1% 行不同的两个文件做行比较 | ≤ 150 ms |
| 10 万条状态项的列表刷新、筛选、展开和滚动 | 第一方主线程工作各 ≤ 50 ms，仅创建可见行单元格 |

## 附录：离屏窗口快照的已验证写法

下面的写法在 `swift test` 进程里实际跑通过（Xcode 27.2，macOS 26），能抓到工具栏、原生表格和附着的 sheet，
不需要屏幕录制权限，也不会在屏幕上出现窗口。`WindowSnapshot` 以它为起点。

```swift
private final class OffscreenWindow: NSWindow {
    // 默认实现会把窗口拉回屏幕内。
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
func makeOffscreenWindow(_ content: some View, size: NSSize, appearance: NSAppearance.Name) -> NSWindow {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let hosting = NSHostingController(rootView: content)
    hosting.sceneBridgingOptions = [.toolbars, .title]       // 让 SwiftUI 的 .toolbar 与标题进入 NSWindow
    let origin = NSPoint(x: -30_000, y: -30_000)
    let window = OffscreenWindow(contentRect: NSRect(origin: origin, size: size),
                                 styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                 backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none                         // 否则头几次抓到的是打开动画中缩小的窗口
    window.appearance = NSAppearance(named: appearance)
    window.contentViewController = hosting
    window.setContentSize(size)
    window.setFrameOrigin(origin)
    window.orderFront(nil)
    return window
}

@MainActor
func png(of window: NSWindow) -> Data? {
    window.displayIfNeeded()
    // 这个符号已从 SDK 头文件移除，但运行时仍在；抓取本进程自己的窗口不需要授权。
    typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    let create = unsafeBitCast(symbol, to: Create.self)
    // .null = 窗口自身范围；8 = 仅此窗口；1 = 不含阴影外框
    guard let image = create(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}
```

- 图像以窗口逻辑尺寸乘以后备缩放比例（Retina 上为 2 倍）保存。必须关闭窗口的打开动画：否则 `orderFront`
  之后的头几次抓取得到的是动画中缩小约 1.5% 的窗口，四周留出透明边，像素与窗口坐标不再一一对应。
  布局后等待显示器的刷新事件再采集。如果仍抓到调整前的尺寸，随下一帧继续核对，超过限定帧数仍未就绪时保留尺寸错误。
  小范围边缘差异按原像素裁切或补回透明区域。
  附着的 sheet 是另一个窗口，用 `window.attachedSheet` 同样抓取。
- 抓取前等待模型发出的“就绪”事件，再让主运行循环转一圈完成排版；不要用固定时长的睡眠。
- 快照宿主固定使用叠加式滚动条：没有触控板的机器（包括 CI 运行器）默认使用占位的传统滚动条，
  会让同一窗口的列宽比开发机窄一个滚动条的宽度。
- M6a 的传统滚动条快照显式设置测试进程的 `AppleShowScrollBars=Always`，并使用传统滚动条。
  增强对比度快照为离屏窗口指定对应的浅色或深色 `NSAppearance`，并在测试宿主注入增强对比度调色板。
- 拿不到符号或图像时让测试失败并说明原因，不要静默跳过。
