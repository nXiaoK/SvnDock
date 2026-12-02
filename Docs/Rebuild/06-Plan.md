# 实施计划

## 0. 工作方式

- 分支：`rebuild/v1`。`main` 保持不动，M6b 验收后合并。
- 一个里程碑由若干**切片**组成。每个切片：先写出会失败的测试或快照断言 → 实现 → 运行该切片的验收项 → 提交。
  切片之间保持可编译、测试全绿。
- 设计与实现不一致时，先改本目录的文档（同一次提交里），再改代码。与 [README](README.md) 中“维护者已做出的决定”
  冲突的改动不得自行决定，停下来在汇报里提出。
- 细节层面的出入不要停工：文档与视觉稿在某个数值上不一致、某条规则与某个具体取值矛盾时，按文字规则中更严格的一方实现，
  在同一次提交里修正文档或视觉稿，并在汇报的“偏离”里写明。只有会改变产品行为或违背维护者决定的问题才停下来。
- M6b 已从源码树删除 `Legacy/`。需要查阅旧实现时，可从此前的 Git 修订读取。移植业务规则时，沿用相关测试并在提交说明注明来源。
- 禁止出现在 `Sources/` 与 `App/` 中的写法（CI 用脚本检查）：`nonisolated(unsafe)`、`withExtendedLifetime`、
  `DispatchQueue.main.asyncAfter`、`try!`、`fatalError(`（`required init?(coder:)` 除外）、以 `Task.sleep` 做的轮询循环。
- 每个里程碑结束时按 §9 的格式汇报。

验证命令（M0 建立后全程有效）：

```sh
Scripts/test.sh                      # 全部测试（内部设置 DEVELOPER_DIR 并运行 swift test）
Scripts/test.sh --filter <名称>       # 单个测试目标或用例
Scripts/build.sh                     # 生成并构建应用，ad-hoc 签名，输出路径打印在最后一行
Scripts/package.sh                   # 仅在里程碑结束时：dist/ 下的可分发目录
Scripts/fixtures/make-fixtures.py --out <目录> --scenario all
```

## 1. M0 地基（无界面）

两条互不依赖的轨道，可以并行。

### 轨道 A：工程与引擎

| 切片 | 内容 | 验收 |
| --- | --- | --- |
| A1 工具链与 CI | `Scripts/test.sh` 固定 Xcode 27.2；CI 改用带 Xcode 27.2 的 runner，触发 `main`、`rebuild/**`、PR；加入禁用写法检查脚本 | 本机 `Scripts/test.sh` 通过；分支 push 后 CI 为绿（给出 run 链接） |
| A2 目录重组 | 旧 `SvnDockApp`、`SvnDockAppTests`、`SvnDockAgent`、`SvnDockAgentTests`、`SvnDockCoreSmoke`、`FinderExtension`、`FinderExtensionTests`、`SvnDockUITests`、`SvnDockContracts`、旧 `Scripts/*`（夹具脚本除外）、`Packaging/`、`Docs/Audit-2026-09/CoreBenchmark.swift` 用 `git mv` 移入 `Legacy/`；`SvnDockCore` → `Sources/SvnKit`，`SvnDockCoreTests` → `Tests/SvnKitTests`；从 `SvnKit` 删除 Finder 队列、共享存储、角标、跨进程锁、调度器、外部合并及其测试；新的 `Package.swift` | `swift build` 与保留下来的 Core 测试通过；`Legacy/` 不被任何目标引用；仓库根目录只剩 03-Architecture §1 列出的条目加文档 |
| A3 测试支撑 | `TestSupport`：`Sandbox`（临时根、`AppPaths`、私有 `--config-dir`）、夹具入口（五个场景）、等待事件的辅助、“默认路径在测试中被使用即失败”的断言 | 五个场景各有一个冒烟测试校验 `expected.json`；全量测试后真实的 `~/Library/Application Support/SvnDock` 与 `~/Library/Preferences` 没有新增或修改的文件（测试脚本自检） |
| A4 客户端、错误、日志 | `SvnClient`、`SvnError`（错误码映射表）、`SvnLog` 三个去向、可执行文件定位与版本检测、网络命令超时 | 映射表单元测试；真实 svn 触发并识别：过期（`incoming` 夹具）、非工作副本、认证失败（本机 `svnserve`）；日志不含密码（测试断言） |
| A5 车道与读用例 | `WorkingCopyEngine`、读写车道；`info`、`status`、`baseContent`、`content`、`rawDiff`、`incoming`、`log`（分页、搜索、HEAD 起始）、`revision`、`blame`、`conflict` | 车道语义测试（读并发、写独占、取消）；各用例在夹具上的集成测试；`unicode` 夹具全部路径可读状态、内容与历史 |
| A6 变更分类 | `ChangeNature`、批量分类、缓存与失效 | `eol-noise` 夹具：冷启动 ≤ 3 s，结果与 `expected.json` 一致（1,970 个 `lineEndingsOnly`、4 个 `content`）；第二次分类启动的 svn 进程数为 0；修改其中 1 个文件后只重新分类它 |
| A7 写用例 | 提交（所选节点、上级新增、结果三态与核对）、保持仓库换行符（含日志恢复）、更新（结果条目）、添加、标记删除、还原计划、按块写回、忽略、解决、反向合并、清理、检出、登录与会话凭据 | 每个用例的夹具集成测试，包括：过期提交返回 `failed(.outOfDate)`；提交中途终止进程后 `verifyUncertainCommit` 给出正确结论；保持换行符提交后仓库中该文件仍为 CRLF 且该修订只含真实改动行、工作文件字节恢复原样；遗留日志项在下次启动恢复；`missing` 与 `conflicts` 夹具上的还原、标记删除、解决 |
| A8 登记表 | `SvnDockShared`：`SharedLocation`、登记表 v2 读写、从 v1 导入 | 往返、容错、导入测试（使用临时目录中的旧格式样本） |
| A9 构建路径 | `project.yml`、最小应用目标（空窗口，`--self-check` 打印版本与检测到的 svn 后退出 0）、`Scripts/build.sh`、`Scripts/package.sh`；`AGENTS.md` 同步脚本名 | `Scripts/build.sh` 成功；`codesign --verify --deep --strict` 通过；产物不含 `get-task-allow`；`--self-check` 退出码 0 |

### 轨道 B：CompareKit

| 切片 | 内容 | 验收 |
| --- | --- | --- |
| B1 文本文档 | `TextDocument` 解码、行尾符统计、编码往返 | 04 §6 的解码测试 |
| B2 行比较 | Myers、前后缀裁剪、选项归一化、预算退化、边界滑动 | 性质测试 2,000 组；选项语义；性能：50,000 行 1% 不同 ≤ 150 ms |
| B3 行内差异 | 分词、配对、UTF-16 偏移、预算 | 汉字、制表符、超长行用例 |
| B4 布局 | 并排与单栏布局、折叠与展开、行数统计 | 两侧行数恒等；折叠规则；展开后行号连续 |
| B5 三方合并 | diff3、`MergeDocument`、解决与结果输出 | 04 §6 的合并测试，含 `conflicts` 夹具的三份文件 |

### M0 完成标准

A1–A9 与 B1–B5 的验收项全部通过；CI 为绿；`Sources/` 中没有禁用写法；汇报给出测试数量、分类耗时、构建产物路径。
M0 不打包。

## 2. M1 核心循环（只读）

| 切片 | 内容 | 必须产出的快照 |
| --- | --- | --- |
| 1.1 设计系统 | 令牌与 02 §14.3 的组件；`WindowSnapshot` 工具 | `components-light/dark`（组件陈列页） |
| 1.2 应用模型 | `AppModel`、`WorkingCopyModel`、`AppPaths`、状态落盘与恢复、启动流程（导入登记表 → 缓存快照 → 并发刷新） | — |
| 1.3 主窗口与侧栏 | 三栏骨架、侧栏行与胶囊、排序、右键菜单（只读动作）、工具栏、菜单命令与快捷键、模式切换 | `main-empty`（M2 起用 `welcome` 验证空窗口）、`main-sidebar` |
| 1.4 变更列表 | `ChangesModel`、分区、行、平铺与树形、筛选、选择保持、分类中的状态 | `changes-eol-noise`（折叠态）、`changes-eol-expanded`、`changes-tree` |
| 1.5 比较 | `CompareModel`、`AlignedTextGridView`、工具条、横幅、页脚、概览标尺、特殊内容分支 | `compare-side-by-side`、`compare-unified`、`compare-eol-only`、`compare-added`、`compare-binary`、`compare-properties`、`compare-gb18030` |
| 1.6 概览与多选 | 概览页、数字卡、提示卡、多选摘要 | `overview`、`multi-selection` |
| 1.7 活动与问题 | `ActivityCenter`、活动面板、问题横幅、激活时刷新 | `activity-popover`、`issue-banner` |
| 1.8 打包 | 版本 0.9.0，`Scripts/package.sh`；使用预览期标识（03 §8），可与已安装的旧版并存 | — |

验收（全部在 `eol-noise` 及其它夹具上，由测试自动完成）：

- 登记 `eol-noise` 工作副本后 4 s 内：“变更”分区恰好 5 项（4 个修改、1 个新增），“仅换行符不同”1,970 项且折叠，
  “未纳管”1 项；侧栏变更数为 5。重新启动后 1 s 内达到同样状态且没有启动分类进程。
- 选中一个有真实改动的文件：统计为 `+1 −1`，横幅说明换行符被忽略；关闭“忽略换行符”后统计变为整文件。
- 并排比较的结构断言：两栏行数相等、任意行纵坐标相等、最长行可完整滚动到可见；窗口从 1440 缩到 1080 再放大后仍成立。
- 刷新 3 次：选择、展开状态、比较的第一可见行都不变；刷新期间列表可滚动、可选择。
- 两个工作副本之间来回切换不启动任何 svn 进程（数据未过期时），各自的选择与模式保持。
- 主线程单次停顿 ≤ 50 ms（测试里用心跳任务测量）。
- 全部快照生成，浅色与深色各一份；汇报里列出路径。

## 3. M2 写操作

| 切片 | 内容 | 快照 |
| --- | --- | --- |
| 2.1 勾选与草稿 | 提交范围规则、排除集合、草稿与最近说明的持久化、提交区 | `composer-ready`、`composer-disabled`、`changes-excluded-tag` |
| 2.2 提交 | 执行、进度、停止、结果三态与自动核对、保持仓库换行符、成功摘要 | `commit-progress`、`commit-success`、`commit-out-of-date` |
| 2.3 更新 | 更新、更新到指定修订、全部更新、传入检查、更新结果页 | `update-result`、`sidebar-incoming` |
| 2.4 本地操作 | 添加、还原（确认框）、还原此块与撤销、标记删除、从磁盘恢复、忽略、清理 | `revert-confirm`、`missing-section`、`hunk-revert-hover`、`ignore-added-confirm`、`ignore-rules-editor` |
| 2.5 工作副本管理 | 添加（含拖入）、检出、停止管理、重命名、仓库地址迁移、欢迎页 | `welcome`、`checkout-sheet`、`checkout-default-directory`、`relocate-sheet` |
| 2.6 登录与恢复 | 登录表单、会话凭据、失败后自动重试、02 §9 错误表的全部恢复动作 | `login-sheet`、每类错误一张横幅快照 |
| 2.7 打包 | 版本 0.9.1 | — |

验收：

- 不选任何行直接提交：只提交勾选的实际变更；`eol-noise` 上提交后仓库新修订恰好包含那 4 个修改文件和 1 个新增文件。
- 选中 2 个文件执行“仅提交所选…”：提交区显示 2；提交后仓库新修订恰好 2 个文件。
- 取消勾选的文件在刷新和重启后仍未勾选并带“不提交”标签。
- 递归添加临时目录后，右键多选普通新增文件和文件夹执行忽略。确认后目标进入“已忽略”，磁盘内容和其它新增项均保留。
  编辑项目规则验证各层匹配与可选的批量取消添加，编辑父目录规则验证可移除右键添加的规则，并覆盖外部修改规则后的保存冲突。
- 保持仓库换行符：见 M0 A7 的断言，另加界面断言（复选框出现条件、提交后该文件回到“仅换行符不同”）。
- `incoming` 夹具：提交过期文件出现“更新后重试”横幅，点击后先更新再提交成功；更新结果页列出 1 个修改、1 个新增、1 个删除。
  重试成功用例先将本地修改移到上游修改之外的行；保留原始夹具另行核对有冲突时停止重试并保留草稿。
- 提交过程中终止 svn 进程：界面最终给出“已确认提交为 r…”或“确认没有提交”，草稿相应清空或保留。
- 需要认证的夹具仓库：出现登录表单；输入正确凭据后原操作自动完成；错误凭据给出明确提示。测试不写用户钥匙串。
- 在 SVN 设置点击默认检出目录的“选择文件夹…”，验证系统面板打开且仅允许选择文件夹。选定临时目录后检查显示和保存结果，取消后保留原设置。
- 设置默认检出目录后重启，输入夹具地址，确认表单填入以地址末段命名的子目录。更改仓库地址时更新自动填入的路径，并保留手动修改过的路径。
  使用自动生成的位置完成检出，检查工作副本位于预期子目录。清除默认目录后再次打开检出表单，验证本地位置由用户填写。
- 移动临时仓库后，从同一仓库根或当前分支的新地址迁移工作副本。旧地址不可用时仍可迁移，检出分支、本地状态和草稿保留，
  之后可通过新地址继续更新与提交。另一个仓库或分支被拒绝，需登录时在新地址认证后重试。
- 任一工作副本执行写操作期间，另一个工作副本的全部功能可用，本副本的浏览、比较、历史可用。

## 4. M3 历史

| 切片 | 内容 | 快照 |
| --- | --- | --- |
| 3.1 修订列表 | `HistoryModel`、分页、HEAD 起始、“工作副本位于”与“服务器上有新修订”标记 | `history-list` |
| 3.2 搜索与筛选 | 服务端搜索、作者与日期筛选、修订号直达 | `history-search` |
| 3.3 修订详情 | 修订头、更改的文件（平铺与树形、公共前缀、筛选）、比较（含复制与移动来源） | `revision-detail`、`revision-paths-tree` |
| 3.4 文件历史与追溯 | 范围为文件的历史、追溯视图 | `file-history`、`blame` |
| 3.5 修订间比较 | 选两个修订比较 | `revision-range` |
| 3.6 撤销与恢复 | 撤销修订（反向合并）、把文件恢复到某修订 | `reverse-merge-confirm` |

验收：1,000 个修订的夹具分页加载、搜索命中、直达；深 8 层的 Java 包路径在文件列表里文件名完整可读（结构断言：
文件名文本不被截断）；复制与移动的文件比较正确；撤销修订后工作副本出现对应的本地更改；失败时保留已加载的页并可重试。

## 5. M4 冲突

| 切片 | 内容 | 快照 |
| --- | --- | --- |
| 4.1 冲突分区与说明 | 冲突行、冲突说明页、未完成更新的横幅 | `conflict-description` |
| 4.2 合并窗口 | `MergeModel`、三栏对齐、块动作、沟槽按钮、导航、计数 | `merge-initial`、`merge-partly-resolved`、`merge-all-resolved` |
| 4.3 编辑 | 块内编辑、自由编辑模式、撤销与重做 | `merge-block-edit`、`merge-free-edit` |
| 4.4 保存 | 写回、标记已解决、复核、逐个解决流程 | — |
| 4.5 非文本冲突 | 二进制、属性、树冲突 | `conflict-binary`、`conflict-property`、`conflict-tree` |

验收：`conflicts` 夹具的文本冲突打开后为 1 个冲突块、2 个自动合并块；分别用“采用我的”“采用他们的”“两者”“编辑”
解决并保存，文件内容与预期逐字节一致（编码与行尾符符合 04 §5.3），状态不再冲突，三个冲突副本文件已消失；
打开合并窗口后在外部修改工作文件，保存被拒绝并说明原因；二进制、属性、树冲突各走通一种处理。
清理旧外部合并集成的设置、代码和文档。

## 6. M5 Finder 与后台

| 切片 | 内容 |
| --- | --- |
| 5.1 共享格式 | 角标快照 v3、命令收件箱、通知 |
| 5.2 发布与刷新 | 状态更新后写快照；FSEvents 刷新及其过滤、防抖、间隔 |
| 5.3 Finder 扩展 | 扩展目标并入 `project.yml`（预览标识 `com.svndock.app.preview.finder`）；内存索引、角标、菜单、令牌、命令投递 |
| 5.4 命令处理 | URL scheme（预览期为 `svndock-preview`）、收件箱消费与校验、各 `kind` 的界面动作 |
| 5.5 后台与菜单栏 | 后台常驻、登录时启动、菜单栏面板 |
| 5.6 清理与迁移 | 旧共享文件清理：实现并在临时目录上测试，预览版不执行（05 §5） |

验收见 05-Finder-Integration §6。另：`Scripts/build.sh` 的产物内嵌扩展且签名校验通过；
需要真实 Finder 的部分（角标实际出现、菜单实际弹出）列为“需维护者手工验收”，不得写成已通过。

## 7. M6

### 7.1 M6a 收尾复核

沿用预览标识和预览期的 SVN 配置及存储规则。

| 切片 | 内容与验收 | 必须产出的快照 |
| --- | --- | --- |
| 6a.1 | 按 `svn info` 提供的路径排除冲突副本。变更列表、计数、角标、添加及忽略均排除副本；解决后正常显示，无冲突时无额外 SVN 调用 | `changes-conflicts` |
| 6a.2 | 文本、二进制、属性、树冲突沿用已有各类界面逐类解决。文本和属性夹具覆盖标记状态、保留其它类别和最终解决 | `conflict-mixed` |
| 6a.3 | 2,000 行合并文档只更新受影响的行，本机 Release 决定到网格更新 ≤ 20 ms，第一方主线程 ≤ 8 ms。保持三栏、原生视图、滚动位置和选择。逐行对照整份重排，覆盖撤销、重做、块内编辑及折叠 | — |
| 6a.4 | 比较、提交、SVN、高级设置生效并落盘。清除缓存和诊断导出保护凭据；导出前选择位置 | `settings-compare`、`settings-commit`、`settings-svn`、`settings-advanced` |
| 6a.5 | 首次运行面板可跳过且只出现一次；用户主动点击才请求注册登录项或打开系统设置 | `first-run` |
| 6a.6 | 追溯的长代码行可滚动到行末、可选择和复制 | `blame-long-lines` |
| 6a.7 | 在传统滚动条下验证文字、列宽和控件可见性 | 主窗口变更、历史、追溯，合并和设置窗口（`-scrollers`） |
| 6a.8 | 验证 VoiceOver 标签、主要流程的键盘可达性和增强对比度，遵守 02 §14.1 及 §16 | 主要界面（`-contrast`） |
| 6a.9 | 用 10 万条状态验证变更列表虚拟化，刷新、筛选、展开、滚动的第一方主线程工作各 ≤ 50 ms。记录历史详情切换修订的合成时间，原开发机基准约 17 ms，CI 为 37–49 ms | — |
| 6a.10 | 预览版升至 0.9.5 | — |

使用临时夹具跑行为测试和结构断言。快照写入 `.build/snapshots/M6/`，每个场景各有浅色和深色。
验收运行三次 `Scripts/test.sh`、`Scripts/test.sh -c release`、`Scripts/check-source.py`、
`Scripts/build.sh` 及产物的 `--self-check`。VoiceOver 实际朗读、登录项和扩展启用由维护者手工验收。

### 7.2 M6b 切换与发布

维护者试用预览版并确认后才开工。

- 切换到正式标识并接管 0.5.0（03-Architecture §8），合并登记表并归档旧文件（05-Finder-Integration §5）。
  正式版共用 `~/.subversion`（README 决定 7）。
- 删除 `Legacy/`；更新 `README.md`、`README.zh-CN.md`、`Docs/Architecture.md`、`CHANGELOG.md`、`ROADMAP.md`、`DESIGN.md`
  （由 02-Product-Design 取代）；清理不再需要的旧文档。
- 版本 1.0.0，由新工作流发布。维护者处理推送、向 `main` 提交合并请求及打包发布。

首次运行引导、设置六页、菜单栏面板及证书指引各生成浅色和深色离屏窗口快照，保存到 `.build/snapshots/M6b/`。
本机验收包括连续三次 `Scripts/test.sh`、Release 测试、源码检查、构建及隔离的 `--self-check`。
维护者安装后核对旧登记表合并、备份路径、SVN 登录与证书、Finder 角标和菜单命令，并关闭预览扩展。

### 7.3 软件更新

- 模拟 GitHub 正式发行版，验证版本比较、架构与最低系统版本匹配、不可用和限流提示。覆盖下载校验通过和摘要不匹配。
- 以夹具数据生成浅色和深色 `software-update-available` 离屏窗口快照，核对当前版本、新版本和下载入口。
  通过打包验收校验 App 及 Finder 扩展。实际安装由维护者手工验收。

## 8. 旧代码去向

| 旧位置 | 去向 |
| --- | --- |
| `SvnDockCore/ProcessRunner`、`SVNCommandBuilder`、`SVNXMLParser`、`UnifiedDiffParser`、`SVNProgress`、`SVNPath`、`SVNLocalPathResolver`、`SVNExecutableLocator`、`Models`、`SVNRevisionDetails`、`SVNFailureCategory` | `Sources/SvnKit`，按新接口整理；`SVNFailureCategory` 并入 `SvnError` |
| `SvnDockCore/SVNTextDecoder` | 逻辑并入 `CompareKit.TextDocument`，原文件删除 |
| `SvnDockCore/SVNSelectedCommit`、`SVNAdditionUndo`、`SVNMissingDeletion`、`SVNCheckout`、`SVNLocalDifference` | 规则移植进 `WorkingCopyEngine` 的对应用例 |
| `SvnDockCore/SVNExternalMerge` | 删除；原子写回与元数据保留移入 `SafeFileWriter` |
| `SvnDockCore/Finder*`、`CrossProcessWorkingCopyLock`、`WorkingCopyOperationScheduler` | 删除 |
| `SvnDockApp/Store/CoreSvnDockService` | 业务规则移植进 `WorkingCopyEngine`；其余删除 |
| `SvnDockApp/Store/*`（其余）、`SvnDockApp/Models/*` | 不移植；需要的规则按 02 重新实现 |
| `SvnDockApp/Views/StatusOutlineView`、`DiffNativeTextView` | 仅作参考；新实现见 03 §6 与 04 §4 |
| `SvnDockApp/Views/*`（其余） | 不移植 |
| `FinderExtension/*` | M5 重写；菜单令牌与角标位图渲染的做法可移植 |
| `SvnDockAgent/*`、`SvnDockCoreSmoke/*`、`SvnDockContracts/*` | 删除 |
| `SvnDockAppTests/*` | 其中针对真实 svn 的安全与 Unicode 回归移植为 `SvnKitTests`；其余随被测代码删除 |
| 旧 `Scripts/*`、`Packaging/` | 由 `Scripts/build.sh`、`test.sh`、`package.sh` 取代 |

## 9. 汇报格式

每个里程碑（或被要求中途汇报时）给出：

1. **结论**：一两句话，完成了什么、什么没有完成。
2. **提交**：`短哈希 主题` 列表。
3. **验证**：表格，每行是一条实际运行过的命令或测试、结果、关键数字（测试数、耗时、预算对比）。未运行的写“未运行：原因”。
4. **快照**：生成的 PNG 路径列表。
5. **偏离**：与本目录文档不一致的地方及原因；对应文档是否已更新。
6. **遗留**：已知问题、需要维护者手工验收的项目、建议的下一步。
