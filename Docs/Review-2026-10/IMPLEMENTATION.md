# 0.5.0 实施结果

本记录对应 [审查清单](README.md)，保留原报告作为 `e15011e` 基线的历史证据。
当前版本在 `project.yml` 统一为 **0.5.0**；实施状态记录至源码冻结点 `2b16eb8`。
未创建版本标签或宣称 GitHub 发行已发布。

状态含义：**完成**表示已实现所述行为；**部分完成**会列出仍未实施的子项；
**用户延期**仅用于用户明确指定的后续工作。
实现完成与验收完成分别记录，不以编译成功替代 GUI、性能或发行验收。

## 用户明确延期与验证边界

- 用户明确延期英文界面、语法高亮、服务端历史搜索和定时服务器检查。
  英文界面所需的 String Catalog 与 ARCH-16 全面本地化准备一并后续处理。
  当前历史搜索仍限于已加载记录，服务器检查仍由用户触发。
- Beyond Compare 属于本轮接入范围。其安全数据通路已实现；曾启动到评估期窗口或主页，
  尚未验证真实 GUI 中的三方编辑、保存、返回应用和再次审阅的完整流程。
- 独立 Mock 窗口已人工确认选中行的白色 `M` 可辨、⌘K 定位搜索、⌘Y 即时显示
  历史列表并自动选中/展开详情、⌘↵ 提交入口，以及草稿关闭立即保存后重开内容一致。
  自动化工具 `getApp` 首次附着约 9 分钟、后续正常；
  这不是 App 启动耗时测量。XCUITest 流程及测试目标已加入，但 runner 在当前环境
  实际执行 **0 个 UI 用例**，不能记为测试通过。人工检查、Mock 快照和其他 XCTest 不替代该流程。
- Instruments 提供 SwiftUI 模板，但有效隔离录制均没有 SwiftUI tracing 数据。
  [搜索输入直接计数](UIBodyMeasurements.md) 属于临时源码计数器证据，
  不等于原报告要求的 Instruments 前后事件数字。
- Developer ID、正式 App Group provisioning、公证及 stapling 缺少发布身份环境，
  尚未完成；当前分发方式仍是 ad-hoc 签名。实际 Intel 桌面 GUI 与其他 SVN 版本未验证。
- Swift Testing 全面迁移不作为本轮必需改动；保留 XCTest、兼容脚本和注册一致性检查。

## UI 与交互

| 编号 | 状态 | 实施结果与剩余边界 |
| --- | --- | --- |
| UI-01 | 完成 | 修订号使用不分组的字符串，窗口、按钮和还原确认保持 `r9680` 拼写。 |
| UI-02 | 完成 | 同步 DESIGN、App、Finder 和设置图例：修改为琥珀色，添加为绿色加号；颜色与符号同时表达状态。 |
| UI-03 | 完成 | 文件名使用正文色，固定状态字母列；继承的添加、删除、未纳管状态不在每个子项重复。 |
| UI-04 | 完成 | 原生工具栏、工作副本标题/副标题、压缩筛选行；仓库/本地路径移入信息区域。 |
| UI-05 | 完成 | 收敛主窗口重复刷新、登记、检出入口；菜单和快捷键复用同一动作。 |
| UI-06 | 完成 | 共享分段控件、工具栏按钮及横幅，文档区去除装饰性阴影和渐变。 |
| UI-07 | 完成 | 紧凑工作副本行、分支信息、计数及文件夹拖入登记。 |
| UI-08 | 完成 | 按副本记录操作；一个副本执行时可浏览其他副本，确认流程仍受原有写入边界约束。 |
| UI-09 | 完成；一项用户延期 | 原生跨行选择/单侧复制、紧凑行距、对齐、换行开关和悬挂缩进、有限字词高亮；语法高亮延期。 |
| UI-10 | 完成 | 紧凑 Diff 工具条，文件导航与变更块导航使用不同图标/标签，原始补丁复制保留。 |
| UI-11 | 完成 | 常规高度直接显示历史主从详情，紧凑时保留返回导航，不依赖双击延时判断。 |
| UI-12 | 完成 | 修订路径按公共前缀和目录分组，主要显示文件名及父目录；保留筛选与路径复制。 |
| UI-13 | 完成 | 检查器以差异/历史为主，文件信息合并至弹层，文件动作共享实现。 |
| UI-14 | 完成 | 空操作记录栏隐藏；成功提示在 5 秒后消失，工具栏保留记录入口，失败/待确认继续可见。 |
| UI-15 | 完成 | 原生 NSOutlineView 负责虚拟化、键盘展开和焦点选中；取消状态列表 500 行上限，合成目录不进入提交范围。 |
| UI-16 | 完成 | 常用工作副本、选择、文件动作和 Diff 快捷键显示于菜单；破坏性动作仍先确认。 |
| UI-17 | 部分完成 | 可调整说明区、更大的编辑区、每副本最近成功说明、防抖文件草稿；可选的仓库模板属性尚未接入。 |
| UI-18 | 实现完成，GUI 验收受限 | 可调整冲突面板；Beyond Compare 仅接收私有副本，返回后预览并明确应用，随后单独标记已解决；真实三方编辑全流程未验证。 |
| UI-19 | 完成 | 默认关闭的本地 FSEvents、事件合并、忙时延后、激活时检查旧状态；排除 SVN 元数据和已知忽略目录。刷新仍读取本地状态，并非增量 SVN 状态算法。 |
| UI-20 | 完成 | 差异筛选状态、树/平铺选项、禁用原因和简短横幅；安全确认保留完整范围说明。 |
| UI-21 | 部分完成；本地化用户延期 | 原生 disclosure、Diff 文本标签、增强对比度状态色及最小 11pt 辅助元数据已实现；全面 VoiceOver 人工走查未完成；英文延期，String Catalog 随该工作后续处理。 |

## UI 性能与状态架构

| 编号 | 状态 | 实施结果与剩余边界 |
| --- | --- | --- |
| UIP-01 | 实现完成，性能验收受限 | 文件行不再持有 Store；右键菜单按需创建。直接计数确认无关搜索不重新请求原生 cell，Instruments 数字仍缺失。 |
| UIP-02 | 完成 | 状态树按快照缓存，大快照在后台构建；无关选择/焦点变化复用树。 |
| UIP-03 | 完成 | 草稿 400ms 防抖，关闭时刷新保存；不再逐键把完整路径集合写 UserDefaults。 |
| UIP-04 | 完成，快照验收受限 | `fbdad8d` 以阈值化 onGeometryChange 替代提交和历史整体 GeometryReader；10 项回归、6 份浅深快照已运行，NSHosting 原生 List 黑区使截图不能算完整视觉基线。 |
| ARCH-01 | 实现完成，性能验收受限 | WorkspaceStore、StatusListStore、DifferenceFilterController、SelectionStore、InspectorStore、OperationCoordinator、FinderCommandRouter、CommitStore 及 WorkingCopyActionStore 各持有对应状态；源码冻结时门面 817 行，仍低于 1,000 行。Instruments 验收未完成。 |
| ARCH-02 | 实现完成，GUI 验收受限 | 复用快照顺序、小选区差量更新、相同 ID 跳过及菜单资格缓存；[10 万项 Release 模型实测](SelectionMeasurements.md)全选 40.96–47.66ms、去掉一项 47.31–49.65ms、菜单值准备 17.82–19.14ms。实际菜单显示和整帧延迟未测。 |
| ARCH-03 | 完成模型验收 | 路径字典与前缀区间索引；[10 万条目/100 目录实测](SelectionMeasurements.md)路由 10,000 个匹配为 2.77–4.27ms，100 精确文件为 0.17–0.33ms，达到 50ms 模型目标；预建索引成本及队列 I/O 不在计时内。 |
| ARCH-04 | 完成 | 失败保留已知仓库身份与准确警告；持久元数据缓存先显示，随后刷新，避免重新读取失败被误报为仓库身份变更。 |
| ARCH-05 | 完成 | Finder 初始化/恢复失败可见，提供重试；不再静默把集成禁用。 |
| ARCH-06 | 完成 | continuation 驱动的 FIFO/事件闸门代替 Store 中的固定间隔轮询。 |
| ARCH-07 | 实现完成，最终全量验收中 | `ca3db89` 使用 fresh SVN 身份、BASE 修订及文件 dev/inode/size/mtime/ctime 指纹缓存，属性/切换/未知/取消保守不复用；隐藏集合增量更新。`8ceaa9d` 已补状态加工中的属性映射；仍待全量最终集成回归。 |
| ARCH-08 | 完成 | 保存任务句柄并按副本取消；提交中断保留草稿、报告不确定结果，不自动重试。 |
| ARCH-09 | 完成 | 条目 ID 初始化时存储，路径改变时更新；10 万选区实测见 ARCH-02，不将整体改善仅归因于 ID 存储。 |
| ARCH-10 | 完成 | 私有文件草稿、原子写、防抖、旧 UserDefaults 迁移和停止管理后的清理。 |
| ARCH-11 | 完成 | 登记校验重复 ID/路径并报可恢复错误，启动不再因 Dictionary 唯一键 trap 崩溃；不静默覆盖坏记录。 |
| ARCH-12 | 完成 | `8ceaa9d` 将不可变状态/目录/远端快照映射移至可取消后台任务，按批复用根 resolver；await 后重核登记，已发布角标保留通知。14 项状态/服务/Unicode/登记和 mapper 回归通过，含 10 万映射时 actor 响应及取消。 |
| ARCH-13 | 完成 | `d68727d` 统一 12 种主弹窗的活动状态，Store 驱动副本/Inspector 加载、Finder 收尾及队列继续；保留计算属性兼容入口，覆盖原生 binding 先置 false 的确认顺序和无视图取消。 |
| ARCH-14 | 完成 | `00da443` 顺序排队错误，支持按 ID 精确移除并避免 alert 间隙越过确认门禁；`e14c5cc` 单独修正停止管理错误标题，无法核验结果保留。 |
| ARCH-15 | 完成本轮清理；兼容接口保留 | `b9dc999` 统一生产 SVNPath 词法包含边界及六路 Finder 执行前失败收尾；Mock 的 `.`/尾斜杠旧语义保留，文件动作/元数据合并复用已完成。仍有 fixture、Unicode 安全集成和默认适配调用的 history/无进度 update/commit 接口保留，未做破坏兼容的全面协议改写。 |
| ARCH-16 | 随用户延期的英文界面后续处理 | String Catalog 和全面字符串/结构化错误迁移属于该项技术准备，与英文界面同步后续处理。 |
| ARCH-17 | 部分完成 | 共享取消感知等待、注册一致性检查及独立状态回归已加入；尚无完整可配置 Fake 基类，部分测试仍依赖有界等待。 |
| ARCH-18 | 部分完成 | 停用 ID 复活、并发登记覆盖及 500 行树截断已修复；`2b16eb8` 修正同 ID Finder 目标替换/移除后的选区缓存；忽略项重复排序仍需核对/清理。 |

## Core、Finder 与 Agent

| 编号 | 状态 | 实施结果与剩余边界 |
| --- | --- | --- |
| CORE-01 | 完成 | POSIX spawn 保留 UTF-8 参数字节和模型路径拼写；Unicode 文件生命周期有临时 SVN 回归。 |
| CORE-02 | 完成 | 提交说明及属性写入显式 `--encoding UTF-8`，不受用户 log-encoding 干扰。 |
| CORE-03 | 完成 | 本地和历史 Diff 固定 unified 选项，不受用户忽略空白的 diff-extensions 改写。 |
| CORE-04 | 完成 | 仓库 URL 的选定目标按解码后的路径比较，分号等合法文件名不再误报 switched。 |
| CORE-05 | 完成 | HEAD 已删除路径的历史查询安全回退 BASE。 |
| CORE-06 | 完成 | UTF-8/GB18030 严格解码、原始字节保留及显示编码切换，失败不静默替换乱码。 |
| CORE-07 | 完成 | 共享文件锁等待放在专用 I/O 执行边界，取消会释放已获 lease；不在 cooperative executor 上阻塞 flock。 |
| CORE-08 | 完成 | 每副本角标分片、相对路径、单 owner 与 Finder 后台解码；兼容旧快照且保留失效/归属边界。 |
| CORE-09 | 完成评估与输出保留优化 | 32 并发双向管道测试未复现死锁，故未做事件驱动重写；提交/更新/检出流式输出可只保留 stderr，仍执行输出上限和回调。不能称 DispatchSource 重写已完成。 |
| CORE-10 | 实现完成，交互验收受限 | 认证/证书引导、安全读预检失败分类、诊断与回执保留已加入；不自动信任证书或保存密码。诊断 UI 仍需最终集成验证，Agent 未嵌入产品。 |
| CORE-11 | 本轮修复完成；保留产品建议 | lstat 节点类型、角标祖先提前停止、Finder 分片/集合、预编译进度解析、builder 输出限制已完成；`b9bb810` 对 256KiB Finder 命令在发送前给明确引导，`0c2945f` 为大批 resolve 使用 targets、预检/核验在同 lease 下有限分批且只写一次；4,100 个 Unicode 路径和末批失败零写回归通过。status/diff/proplist 不支持该原生参数、log 多目标真实执行也不受支持，保留明确参数错误，不伪造静默分批；svn 路径/版本设置、可配置网络超时列为后续产品建议。 |
| CORE-12 | 完成 | 共享 Foundation-only JSON 契约/路径规则，保留既有日期和外部 API 适配语义；`f868eb7` 将六个旧队列/整快照入口限制到 Testing SPI，12 个旧 wire/queue/corrupt fixture 显式导入，生产 App/Agent 无旧调用，并移除未用执行器。正常 import 负向编译验证 SPI 边界；路径字面/物理校验分层已写入架构说明。 |

## 工程化

| 编号 | 状态 | 实施结果与剩余边界 |
| --- | --- | --- |
| ENG-01 | 完成 | 0.5.0 单一版本来源，构建号取提交数；仅版本标签/手动请求触发发行，分支推送运行 CI。 |
| ENG-02 | 完成配置，云端结果待运行 | CI 加入回归脚本、便携目录、临时 SVN 集成与 XcodeGen 测试构建；本地检查不替代本次推送后的云端执行结果。 |
| ENG-03 | 完成防漂移；迁移不在本轮必需范围 | 补遗失 XCTest 包装、自动检查 App 注册、Finder 自动发现测试，App smoke 不依赖 SwiftPM 私有对象路径。保留 XCTest 与脚本。 |
| ENG-04 | 部分完成，UI runner 受限 | 主窗口/提交/修订详情浅深色快照和 Mock UI 流程已加入；人工确认 M 选中对比、⌘K、⌘Y、⌘↵、历史自动详情及草稿关闭/重开；XCUITest 实际 0 用例，且 NSHosting 快照有原生列表黑区，不能宣称完整视觉/自动端到端通过。 |
| ENG-05 | 完成 | SwiftPM、XcodeGen 和脚本统一 Swift 6 语言模式及严格并发检查。 |
| ENG-06 | 完成 | 构建版本、源清单、契约构建和签名原语集中于 Scripts/lib，保留本地安装事务/回滚边界。 |
| ENG-07 | 完成脚本与源码验收 | package-dist 统一目录/ZIP/checksum/manifest，校验架构、签名、revision、解压后的内容；仅显式 `--keep` 清理可识别旧包。 |
| ENG-08 | 完成来源标识，逐字节复现未验证 | 两条构建路径嵌入 revision/dirty 标记；正式打包拒绝脏源码并在发布前复核 HEAD。设置 SOURCE_DATE_EPOCH，不声称签名 Mach-O 逐字节一致。 |
| ENG-09 | 环境限制 | 仅 ad-hoc；正式 Developer ID、provisioning、公证和 stapling 没有完成。 |
| ENG-10 | 完成同步 | 中英文入口、Roadmap、构建/架构说明和 0.5.0 版本同步；本实施结果保留已知限制。 |
| ENG-11 | 部分完成 | Actions 固定 SHA、CI Xcode 明确、SVN 1.14 检查、缓存及任务收敛已做；Homebrew 精确补丁固定和更多 macOS 版本矩阵尚未实施。 |
| ENG-12 | 完成 | 贡献者 PR 流程和项目自动化提交/打包/推送授权分工已说明，两条 ZIP 路径使用 ditto。 |
| ENG-13 | 完成所述维护项 | Core benchmark 纳入 SwiftPM 构建，未提交 dist 产物；图标源保留现有格式，不做无关删除。 |

## 验证与交付记录

- 版本一致性静态断言通过：`project.yml`、两份 README、CHANGELOG 与三份 plist 宏。
- 三份 plist lint、打包脚本 shell 语法、`Scripts/test-package-dist.py` 保留策略回归通过。
- 原生 Diff 定向回归、Finder 回归及严格 Xcode 测试构建已运行；外部合并临时 SVN 测试覆盖
  review receipt、并发改写、symlink、退役副本、MIME、大小、编码 hint、ACL/xattr；
  `db697b7` 另验证同大小/mtime 改写及无关二进制自定义属性不会被误当 MIME。

最终源码为 `2b16eb8`，后续提交仅补充说明文档。该源码的完整验收结果如下：

| 检查 | 实际结果 |
| --- | --- |
| `swift build`（Swift 6，warnings-as-errors） | 通过，无源码警告 |
| 完整 `swift test --disable-sandbox`（完整 Xcode，warnings-as-errors） | 320 项 XCTest，0 失败；其中 1 项可选快照默认跳过。Core 159、App 125、Finder 32、Agent 4 |
| `Scripts/test-app-regressions.sh` | 44 组、59 个入口全部通过 |
| `Scripts/test-finder-regressions.sh` | 37 项通过，包含签名构建专属分支 |
| `SVNDOCK_TARGETS_INTEGRATION=1` Core smoke | 15 组通过；真实 1,002 目标还原保留未选兄弟文件，精确 info 与单文件提交通过 |
| `Scripts/test-portable-shared-directory.sh` | App/Core 与 Finder 账户目录、构建模式隔离通过 |
| 注册一致性、包保留策略、`git diff --check origin/main` | 全部通过 |
| `xcodegen generate` + 严格 `xcodebuild build-for-testing` | 通过；这只证明 UI 测试目标可构建，不代表 XCUITest 已执行 |

带输出目录的定向快照运行另有 10 项回归通过，生成六份浅色/深色图像；
原生 SwiftUI List 的合成黑区仍在前述限制中，不能视为完整截图验收。
本轮最终检查的原始日志保留于本机 `/private/tmp/svndock-final-*.log`，不纳入源代码。

分发使用 `Scripts/package-dist.sh`，仅打包已提交的干净源码。
最终 App、ZIP、架构、源码修订号及校验和由产物目录的 `package.json`、
`SHA256SUMS` 和本轮交付消息共同记录；不将二进制产物提交到仓库。

首份 Instruments 尝试错误解析到了已安装 App，不能当作隔离基准。
真实服务曾执行状态读取和 Finder 队列检查，该进程在录制结束后被停止；
采样无法证明是否消费过具体命令。残留暂停进程已清理。后续使用唯一名称/独立 bundle 的
Mock 数据；本报告不收录真实工作副本内容或系统原始日志。
