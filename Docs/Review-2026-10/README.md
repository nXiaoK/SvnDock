# SvnDock 代码与 UI 审查报告（2026 年 10 月）

> 本文保留原始审查基线。0.5.0 的逐项实施状态、用户延期和验证限制见
> [实施结果](IMPLEMENTATION.md)，搜索输入的直接计数见
> [UI 更新实测](UIBodyMeasurements.md)。

- 审查基线：`e15011e`（`refactor(service): isolate process progress observation`），工作区干净。
- 审查范围：`SvnDockApp`（视图、Store、服务、模型）、`SvnDockCore`、`FinderExtension`、
  `SvnDockAgent`、构建脚本、测试、CI 和文档；UI 部分结合了 3 张实际运行截图。
- 审查方式：通读视图层代码，对照截图逐项诊断；Core、状态层、工程化三部分由并行审查汇总，
  关键结论已对照源码复核，其中 5 个 Core 问题在临时 SVN 仓库中实际复现。所有问题都附有 `文件:行号`，
  行号对应上述基线；实施前请先确认行号仍然对应（代码可能已变动）。
- 本文是**可执行的优化清单**：每条有编号、优先级、证据、建议和验收标准，后续 agent
  可以按编号逐条实施。

---

## 0. 给执行 agent 的约定（必读）

1. **先读约束**：`AGENTS.md`（自动提交、打包、推送流程）、`DESIGN.md`（桌面视觉规范）、
   `SvnDockApp/Views/StatusVisuals.swift`（共享 token 与控件），以及 `Docs/Architecture.md`
   （信任边界、锁、Finder 队列协议）。
2. **与 DESIGN.md 冲突时**：凡标注【需改 DESIGN.md】的条目，先在同一提交中修改
   `DESIGN.md` 再改代码，避免下一个 agent 按旧规范改回去。
3. **一条一提交**：彼此独立的条目分开提交，提交信息遵循 `type(scope): summary`（英文）。
   相互依赖的条目（例如 UI-02 与 UI-03）可以合并提交。
4. **不得削弱安全行为**：确认弹窗、工作副本锁、路径边界校验、凭据脱敏、"不自动重试"
   语义都必须保留。UI 重构只改呈现方式，不改 SVN 操作范围。
5. **不得编造数据**：mock、预览、截图中不要出现真实仓库地址、作者或项目名（DESIGN.md 也有此要求）。
   本文也已对截图中的服务器地址、作者和项目名做了泛化处理。
6. **验证命令**（详见 §5.1，本次审查全部通过）：
   ```sh
   swift build
   bash Scripts/test-app-regressions.sh
   bash Scripts/test-finder-regressions.sh
   swift run SvnDockCoreSmoke        # Core 与队列回归
   # 本机装有 Xcode 时可运行完整 XCTest（244 个用例）：
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
   ```
   只用 Command Line Tools 时 `swift test` 会报 `no such module 'XCTest'`，属于已知环境限制，
   需要在提交说明里如实记录。
7. **优先级定义**：
   - **P0**：可见缺陷、数据或安全风险、严重影响核心流程，应尽快修复。
   - **P1**：明显的体验、性能或可维护性问题，属于本轮重点。
   - **P2**：打磨、功能补齐和长期演进。

---

## 1. 总评

### 1.1 做得好的地方（重构时保留）

- **安全边界设计扎实**：SVN 通过 `Process` + 参数数组调用，不经过 shell；目标路径按组件做包含校验
  （符号链接由各调用方另行检查，见 CORE-12）；App 与 Agent 共用 `flock` 工作副本锁；Finder 扩展不运行 SVN，只读快照、
  投递不可变命令。`Docs/Architecture.md` 对状态机写得很清楚。
- **对"不确定结果"的处理很克制**：提交中断时保留草稿、`executing` 状态的孤儿命令进入
  `command-uncertain` 而不是重放，冲突处理后在锁内重新核验。
- **大数据量意识**：状态快照数组复用、diff 预览限制（1 MiB / 1 万行 / 单行 16 KiB）、历史分页、
  过期请求取消等，已有 `Docs/Audit-2026-09` 的基准数据。
- **进度视图已从 Store 中拆出**（`SvnDockTransferProgressView` 单独观察 `SvnDockTransferProgressModel`），
  这是后面拆分 Store 时可以沿用的模式。
- **回归测试覆盖面广**：App 侧约 40 组 RegressionChecks/RegressionTests，Core 有 smoke 套件。

### 1.2 最主要的问题

| # | 问题 | 编号 | 优先级 |
| --- | --- | --- | --- |
| 1 | 传给 svn 的路径被 Foundation 转成 NFD，NFC 命名的文件（重音字母、韩文、部分日文/兼容汉字）所有按路径操作都会失败【已复现】 | CORE-01 | P0 |
| 2 | 提交说明没有 `--encoding UTF-8`，用户配置 `log-encoding = GBK` 时中文说明被**永久**写成乱码【已复现】 | CORE-02 | P0 |
| 3 | 状态颜色在 Finder 角标与 App 内不一致；"已修改"与强调色、选中色、链接色都是同一种蓝，文件列表整片发蓝、像超链接 | UI-02, UI-03 | P0/P1 |
| 4 | 修订号显示为 `r9,680`（被千分位格式化），窗口标题和按钮里都能看到 | UI-01 | P0 |
| 5 | 垂直空间被层层堆叠的栏位占用：第一行文件出现在窗口高度约 42%～52% 处 | UI-04 | P1 |
| 6 | 任何操作（包括本地刷新、检查服务器）都会触发全局交互锁，文件列表整体禁用；更新一个副本时无法浏览其他副本；操作闸门用 50ms 轮询实现 | UI-08, ARCH-06 | P1 |
| 7 | Diff 每行是独立的 SwiftUI `Text`，无法跨行选择复制；没有字词级高亮；行距偏大；换行后缩进错乱；GBK 文件显示乱码 | UI-09, CORE-06 | P1 |
| 8 | 历史面板的紧凑模式阈值是 700pt，大部分窗口尺寸下都退化为"稀疏列表 + 查看所选提交按钮"，详情要多点一次 | UI-11 | P1 |
| 9 | `SvnDockStore` 约 3,900 行、65 个 `@Published`，约 25 个视图（含每个列表行）观察它；状态树每次 body 求值都重建，因此需要 500 行显示上限 | ARCH-01, UIP-01, UIP-02, UI-15 | P1 |
| 10 | 同一个动作有多处入口（刷新 ×4、添加工作副本 ×4、检出 ×3），同一窗口里有 5 套分段/选中样式，多处违反 DESIGN.md 的"文档区不用装饰阴影" | UI-05, UI-06 | P1 |
| 11 | 元数据刷新失败会清空仓库身份导致提交被误拦；Finder 集成初始化失败被 `try?` 静默吞掉；登记文件 ID 重复会让 App 启动即崩溃 | ARCH-04, ARCH-05, ARCH-11 | P1 |
| 12 | 测试三处手工注册已出现漂移（有检查从未在 CI 中运行）；没有任何 UI 层测试；每次 push 都发布同版本号的预发布包 | ENG-03, ENG-04, ENG-01 | P1 |

---

## 2. UI 审查（重点）

### 2.1 截图诊断

> 截图均为浅色模式、约 1000pt 宽的主窗口与提交详情窗口。以下用"截图 1/2/3"指代。

**截图 1：主窗口，选中一个只有未纳管文件的工作副本，Diff 标签显示 Java 文件只读预览**

- 顶部"SvnDock"出现两次（系统标题栏 + 自定义命令栏左侧的图标和名称），命令栏高 66pt，
  搜索框占 330pt 宽。
- 工作副本头部（98pt）显示名称、"根目录基线 r10"、仓库 URL、本地路径；右侧是
  "本地：1 项未纳管 / 服务器：未检查 / 本地刷新 11:13"。
- 中栏依次是："工作区"大标题与"发现 1 个未纳管项目"、刷新按钮（与命令栏"刷新本地"重复）、
  **居中**的筛选胶囊（其余内容都左对齐）、"显示全部差异 ⌄"、"目录树 + 三个小图标"、
  "推荐忽略项… 按项目识别"常驻横条，之后才是文件树。第一行文件位于窗口高度约 42% 处。
- 文件树中 13 个子项**每一行都重复显示橙色 9pt 的"未纳管"**，因为父目录本身就是未纳管的，
  这些标签全是冗余噪音。
- 命令栏"提交"按钮呈灰色禁用，但没有任何提示说明原因（只有未纳管文件，需要先添加）。
- 右栏标签条（差异 / 历史 / 信息）选中项是白底 + 阴影 + 蓝边卡片；文件头部高约 130pt；
  "工作副本 · 只读预览"与下方"未纳管文件 · 只读内容预览 · UTF-8"重复表达"只读预览"；
  "工作副本"前面用的是 `arrow.triangle.branch`（分支）图标，语义误导。
- 底部常驻一条"本次运行暂无更新、提交或冲突处理记录"，没有记录时也占 34pt。

**截图 2：提交详情独立窗口（并排 Diff）**

- 窗口标题是 **"r9,680 — 提交详情"**，而正文左上角是 "r9680"，两处格式不一致（UI-01）。
- 左侧变更路径列表每行都是完整仓库路径并在**中间**截断（`/trunk/sourcecode/XXXX…/domain/model/Foo.java`），
  最有信息量的目录段被截掉，公共前缀在 34 行里重复了 34 次。
- 右侧有**两组外观完全相同的 ↑/↓**：路径栏里的是"上一个/下一个文件"，Diff 工具条里的是
  "上一处/下一处变更"；两组都是带边框的 34pt 方块，工具条整体较重。
- Diff 区域是一张带圆角边框的卡片，四周又留了 16pt 边距（卡片套卡片）。
- 并排模式下长行自动换行，续行从代码列最左侧开始，丢失了原有缩进（截图中第 162–163、
  173–176 行），阅读 Java 方法签名时很难对齐；目前没有关闭换行的开关。
- 改动行整行着色，但 `selectFooByYear` → `selectFooByCode` 这类只改了几个字符的行**没有字词级高亮**。
- 行高约为截图 1 中原生 `NSTextView` 行高的 1.4 倍（每行有上下 3pt 内边距和 3pt 行间距），同屏代码量偏少。

**截图 3：主窗口，大工作副本（2,083 项、24 个冲突），右侧为历史标签**

- 冲突这一个事实同时出现在 4 处：侧栏红色徽标 24、头部"本地：24 项冲突"、筛选胶囊"冲突 24"、
  列表上方红色横幅（含两个按钮）。横幅把文件树进一步下推，第一行文件出现在窗口高度约 52% 处。
- **文件名全部被染成蓝色**（"已修改"使用强调色），右侧再跟一个 9pt 的蓝色"已修改"；选中行是浅蓝底，
  和未选中行的对比很弱，整片列表看起来像一组超链接。
- 底部显示"2,083 项 已显示 500 项"以及单独一行"选择全部 2,083 项"，这是 500 行渲染上限带来的副作用。
- 历史标签里只有 2 条记录，下面是大片空白，底部有一个"查看所选提交 **r9,680**"链接；必须再点一次
  才能看到变更文件和 Diff，因为右栏高度低于 700pt 的紧凑阈值（UI-11）。
- 右下角有一个被裁切的白色浮层（内容像是"测试…【测试】…"）。代码中没有对应文案，推测是其他应用的
  通知或窗口，**不是 SvnDock 的问题**；如果复现时确认属于 SvnDock，需要另行排查。

### 2.2 目标布局（建议）

主窗口：用原生工具栏承载命令和搜索，压缩头部，把列表区域还给内容。

```
┌──────────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [◧]  ProjectA  ▾        ↻   ⇣更新   ⇡提交   🕘历史   ⋯        🔍 搜索文件或路径 ⌘K │ ← 原生 toolbar
│             trunk · r10 · 本地 11:13 · 服务器 未检查 ▾                                   │ ← subtitle（一行）
├───────────────┬──────────────────────────────────────┬───────────────────────────────┤
│ 工作副本    ＋ │ 全部 1 │ 变更 0 │ 冲突 0 │ 未纳管 1 │ 忽略    ⚙︎ ▾ │ 差异 │ 历史              ⓘ  ⤢ │
│               │ ⚠ 24 个冲突未解决                   审阅… ✕│ J  FooServiceImpl.java   ? 未纳管 │
│ ▣ ProjectA  1 │ ▾ module-a/                       ?  │    module-a/backup · 9/8 16:27  │
│   trunk       │   ▸ docs/                            │──────────────────────────────── │
│ ▣ ProjectB  8 │   ▾ backup/                          │  1  package com.example…        │
│   branches/x  │      J FooServiceImpl.java           │  2                              │
│ ▣ ProjectC 40●│      J BarServiceImpl.java           │  3  import …                    │
│   trunk       │                                      │                                 │
│               │                                      │                                 │
│               │ 13 项 · 已选择 1                       │                                 │
│ ⚙︎             │                                      │                                 │
└───────────────┴──────────────────────────────────────┴───────────────────────────────┘
   （状态栏只在有操作或记录时出现：✓ ProjectA 更新完成 · 11:13 · 操作记录 3）
```

要点：

- 标题、命令和搜索放进原生 `toolbar`（窗口已经设置了 `.windowToolbarStyle(.unifiedCompact)`，
  只是没有放任何 toolbar item）；`navigationTitle` = 工作副本名，`navigationSubtitle` = 分支 · 基线 · 刷新时间。
- 仓库 URL 和本地路径移到标题旁的下拉菜单或"信息"弹层里（菜单中提供复制）。
- 筛选、差异筛选、树操作合并为一行；冲突或缺失提示只在存在时以单行横幅出现，可以收起。
- 状态改用固定宽度的单字母徽标列（`M` `A` `D` `R` `C` `?` `!` `I`），文件名保持正文色。
- 侧栏行高压缩到 44–52pt，第二行显示分支而不是被截断的本地路径。

提交详情窗口：

```
┌ r9680 — 提交详情 ───────────────────────────────────────────────────────────────┐
│ r9680 · author · 2025-10-21 15:23 · "提交说明第一行…"  ⌄              ⟳          │
├──────────────────────────────┬───────────────────────────────────────────────────┤
│ 🔍 筛选路径        34 项      │ M  FooMapper.java   +7 −3                          │
│ /trunk/src/…/project/xc/     │    …/project/xc/mapper     合并│并排│原文  ↑↓  ⧉  ⋯  │
│ ▾ domain/dto                 │────────────────────────────────────────────────────│
│    A  ChildRow.java          │ 160 −  Foo selectBy[Year](@Param("y") Integer y);   │
│    M  ParentRow.java         │ 160 +  Foo selectBy[Code](@Param("y") Integer y);   │
│ ▾ mapper                     │                                                     │
│ ▸  M  FooMapper.java         │                                                     │
└──────────────────────────────┴───────────────────────────────────────────────────┘
```

### 2.3 UI 问题清单

#### UI-01 修订号被千分位格式化（P0）

- **现象**：截图 2 窗口标题 "r9,680 — 提交详情"，截图 3 "查看所选提交 r9,680"。
- **原因**：在 `LocalizedStringKey` 字面量中插值 `Int` 时，SwiftUI 会按当前 locale 格式化数字。
- **位置**：`SvnDockApp/SvnDockApp.swift:54`、`SvnDockApp/Views/HistoryInspectorView.swift:256`、
  `SvnDockApp/Views/HistoryRevisionView.swift:271`、`:314`、`SvnDockApp/Views/FileRestoreSheet.swift:47`、`:55`。
  其他用 `Text(verbatim:)` 的地方（如 `HistoryInspectorView.swift:505`）是正确的。
- **建议**：新增一个统一的格式化入口（例如 `SvnDockRevision.label(_ revision: Int) -> String`，返回 `"r\(revision)"`），
  所有修订号显示都改为 `Text(verbatim:)` 或传入 `String`。`navigationTitle` 改用 `String` 重载。
- **验收**：在 `en_US` 和 `zh_CN` 下，所有修订号都显示为 `r9680`；增加一条回归检查，扫描视图源码中
  `"…r\(` 出现在 `Text(`/`Label(`/`navigationTitle(`/`ProgressView(` 字面量里的情况。

#### UI-02 状态色语义统一（P0）【需改 DESIGN.md】

- **现象**：
  - Finder 角标：未修改 = 绿、**已修改 = 黄**、**已添加 = 蓝**、冲突/删除/缺失 = 红、**未纳管 = 灰**
    （`FinderExtension/SharedModels.swift:132-141`，设置页图例 `SvnDockApp/Views/SvnDockSettingsView.swift:103`）。
  - App 内：**已修改 = 强调蓝 `#2B66FF`**、**已添加 = 绿**、**未纳管 = 橙**
    （`SvnDockApp/Views/StatusVisuals.swift:172-184`）。
  - 同一个蓝色同时表示"已修改"、选中背景、链接、主按钮、标签激活态（`SvnDockTheme.accent`）。
- **影响**：用户在 Finder 和 App 之间来回切换时，颜色传达的意思相反；截图 3 中整片文件名变蓝，
  无法一眼区分选中行和状态。
- **建议**：
  1. 在 `StatusVisuals.swift` 中新增语义状态色 token，**强调色只用于选中、焦点、主操作和链接**：

     | 状态 | 字母 | App 文本色（浅 / 深） | Finder 角标 | 说明 |
     | --- | --- | --- | --- | --- |
     | 已修改 | M | 琥珀 `#B26A00` / `#F2B54A` | systemYellow ✎（保持） | 文字用深琥珀保证对比度，与 Finder 同一色相 |
     | 已添加 | A | 绿 `#159D43` / `#64D98B` | 建议改为 systemGreen ＋ | 与 Diff 中 `+` 行一致，符合 DESIGN.md "绿表示新增" |
     | 已删除 / 缺失 | D / ! | 红 `#E94545` / `#FF827C` | systemRed（保持） | 缺失可用虚线框或 `!` 区分 |
     | 冲突 | C | 红 + `exclamationmark.triangle.fill` | systemRed（保持） | 必须配合图标，不只靠颜色 |
     | 已替换 | R | 靛蓝 `#5856D6` / `#A5A3FF` | — | |
     | 未纳管 | ? | 次要灰 `#6B7280` / `#9CA3AF` | systemGray（保持） | 与 SVN 的 `?` 和 Finder 一致 |
     | 已忽略 | I | 灰 50% | systemGray（保持） | |

  2. Finder 中"已添加"由蓝改绿后，会与"未修改"的绿色对勾同色相（图标形状不同）。可以二选一：
     接受这一点（靠符号区分），或在设置中增加"隐藏未修改项目的角标"（默认开启也合理，可减少
     Finder 噪音）。**这一点属于产品决策，请先与维护者确认。**
  3. 状态 → 颜色/符号的映射放在共享位置（可以放在 Core 的 `BadgeKind` 旁，或 App 与 Finder 各一份但由回归测试比对），
     避免两端再次漂移。同步更新 `SvnDockSettingsView.swift:103` 的图例文字。
- **验收**：同一状态在 Finder 角标、文件树徽标、状态胶囊、设置图例中色相一致；`SvnDockTheme.accent`
  不再出现在 `SvnDockStatusKind.tint` 中；深色模式与"增强对比度"下文本对比度 ≥ 4.5:1。

#### UI-03 文件树行：去染色、徽标化、去重复（P1）

- **现象**：文件名使用状态色（`StatusListView.swift:743`）；状态文字只有 9pt（`:758-761`）；未纳管/新增/删除
  目录下的每个子项都重复显示同一状态（截图 1）；子项数 "13 项" 为 10pt（`:747`）。
- **建议**：
  - 文件名统一用 `SvnDockTheme.text`；目录用 medium 字重。
  - 行尾改为固定宽度（例如 18×18pt）的**单字母徽标** `SvnDockStatusBadge`（字母 10–11pt bold，
    背景 12% 状态色，`help` 显示完整状态名与路径，VoiceOver 读完整状态名）。
  - **继承状态**：如果某行的状态与最近的、已经显示状态的祖先目录相同（未纳管、新增、删除目录的子项），
    则不显示徽标或降为 40% 不透明度。
  - 目录行可以显示聚合计数（如 `3M 1A`），代替"13 项"。
  - 远程状态（`arrow.down.circle`）和切换分支（`arrow.triangle.branch`）图标保留，但放在徽标左侧的固定列。
- **验收**：截图 1 场景只有顶层目录显示 `?`；截图 3 场景中文件名为正文色，选中行能一眼识别；
  所有文字 ≥ 11pt（单字母徽标除外，≥ 10pt bold）。

#### UI-04 压缩纵向 chrome，把空间还给列表（P1）【需改 DESIGN.md】

> DESIGN.md 要求保留"单一命令栏"和"工作副本摘要"。本条仍保留二者，只是改为原生 toolbar 和 subtitle 的形式；
> 实施时请在 DESIGN.md 中写明新形式，并去掉"20 pt section titles"对中栏"工作区"标题的约束。

- **现象**：第一行文件之前依次是：系统标题栏、自定义命令栏 66pt（`SvnDockRootView.swift:167-268`）、
  工作副本头部 98pt（`:291-353`）、"工作区"标题行约 70pt（`StatusListView.swift:282-309`）、筛选胶囊约 44pt
  （`:333-389`）、差异筛选行（`:401-452`）、"目录树"工具行（`:499-525`）、"推荐忽略项"横条约 38pt（`:31-45`），
  以及按需出现的 Finder 目标卡片、冲突横幅、缺失横幅、忽略提示（`:47-149`）。
- **建议**（按收益排序）：
  1. **改用原生 toolbar**：把刷新/检查服务器/更新/提交/历史/更多放进 `.toolbar { ToolbarItemGroup }`，
     搜索改用 `.searchable(text:placement: .toolbar)`，保留 ⌘K（或改为系统惯例 ⌘F）。删除自定义命令栏
     和重复的品牌标识。约节省 66pt。
  2. **头部压缩为 subtitle**：`navigationSubtitle` 显示"分支 · 基线 · 本地刷新时间"；服务器状态做成
     toolbar 中的一个小按钮或 subtitle 中的可点击文字；仓库 URL 与本地路径放进标题菜单或信息弹层。约节省 98pt。
  3. **删除"工作区"标题行**：摘要文字移到列表底部状态栏；刷新按钮删除（toolbar 已有）。约节省 70pt。
  4. **筛选与树操作合并为一行**（约 32pt）：左侧分段控件，右侧一个"⚙︎"菜单，内含差异筛选、合并空目录、
     展开/收起全部、平铺/树形视图切换。
  5. **"推荐忽略项"不再常驻**：放进 toolbar"更多"菜单和列表右键菜单；仅当检测到构建产物等可忽略项时，
     在列表顶部显示一次可关闭的提示（"发现 12 个常见构建输出，添加忽略规则？"）。
  6. **横幅统一为单行** `SvnDockBanner`（图标 + 一句话 + 主操作 + 收起），长说明放进 `help` 或"了解更多"。
- **验收**：默认窗口尺寸（1400×860）下，第一行文件距窗口顶部 ≤ 200pt；无横幅时文件列表占中栏高度 ≥ 75%；
  所有原有功能都能在 toolbar、菜单或右键菜单中找到。

#### UI-05 去除重复入口（P1）

| 动作 | 当前入口 | 建议保留 |
| --- | --- | --- |
| 刷新本地状态 | 命令栏、工作区标题行、⌘R 菜单（另有 Diff 头部、历史头部的同款图标，但作用不同） | toolbar + ⌘R；Diff/历史内的刷新改用不同的 help 文案，或收进 `⋯` 菜单 |
| 添加工作副本 | 侧栏 `+`、侧栏底部、命令栏"更多"、⌘O | 侧栏 `+`（菜单：添加已有… / 从仓库检出…）+ ⌘O；支持拖入文件夹 |
| 从仓库检出 | 侧栏底部、命令栏"更多"、⌘N | 侧栏 `+` 菜单 + ⌘N |
| 查看历史 | 命令栏、右键菜单、侧栏"工作副本操作"、Diff 侧栏 | toolbar + 右键菜单 + 历史标签 |
| 设置 | 侧栏底部、⌘, | ⌘, 与应用菜单；侧栏底部可只留一个齿轮图标 |

侧栏底部 4 个大按钮（`WorkingCopySidebar.swift:81-127`，约 170pt）可以缩减为一行图标或直接删除。

#### UI-06 统一控件样式，移除装饰性阴影与渐变（P1）【需改 DESIGN.md】

- **现象**：同一窗口里有 5 种"分段/选中"样式：状态筛选胶囊（实心强调色，`StatusListView.swift:342-389`）、
  检查器标签（白卡 + 阴影 + 蓝边，`InspectorView.swift:9-39`）、Diff 模式切换（灰轨道 + 白卡 + 阴影，
  `DiffContentView.swift:333-367`）、侧栏卡片选中、历史行卡片选中。筛选胶囊行居中，其余内容左对齐
  （`.fixedSize` 放在居中对齐的 `VStack` 里）。
- **违反 DESIGN.md "Avoid decorative shadows inside document panes"**：`InspectorView.swift:24`、
  `DiffContentView.swift:349`、`CommitSheet.swift:163-169`（渐变圆 + 阴影）、`StatusVisuals.swift:67`、
  `:149-153`（文件夹图标渐变 + 阴影）；命令栏与侧栏背景用了线性渐变（`SvnDockRootView.swift:264`、
  `WorkingCopySidebar.swift:130`）。
- **建议**：
  - 在 `StatusVisuals.swift` 中新增 `SvnDockSegmentedControl<Value>`（高 28pt、圆角 8、选中态 = 强调色 12% 底 +
    强调色文字，无阴影），用于状态筛选、检查器标签、Diff 模式；或者直接使用原生 `Picker(.segmented)`。
  - 新增 `SvnDockToolbarIconButton`（28×28，无边框，hover/pressed/disabled 三态），替换 Diff 工具条里带边框的
    ↑/↓/复制/字号按钮。
  - 去掉上面列出的阴影和渐变；侧栏使用纯色 `SvnDockTheme.sidebar`（或原生 sidebar material）。
  - 筛选行左对齐，与标题对齐。
- **验收**：`grep -n "\.shadow(" SvnDockApp/Views` 只剩主按钮（或为零）；三个分段场景使用同一组件；
  DESIGN.md 记录新的组件规范。

#### UI-07 侧栏：更紧凑、信息更有用（P1）

- **现象**（`WorkingCopySidebar.swift:151-199`）：每行最小高度 66pt；所有副本图标相同；第二行是从中间截断的
  本地路径（`/Users/<用户>/…_BACK/`），几乎没有信息量；名称被徽标挤压截断（`020037_PROJ…`）；
  徽标只显示冲突数**或**变更数中的一个。
- **建议**：
  - 行高 44–52pt；名称 13pt semibold，单行，必要时中间截断；第二行显示**分支相对路径**（`trunk`、
    `branches/release-1.2`），本地路径用 `~` 缩写后放进 `help`。Core 侧的副本模型已经读取了 `repositoryRootURL`
    （`CoreSvnDockService.swift:48`），只需要透传到 UI 模型 `SvnDockWorkingCopy`（`SvnDockModels.swift:10-17`），
    再用 `repositoryURL` 相对它计算分支路径。
  - 徽标显示变更数；有冲突时在徽标旁加红色三角或红点；从未刷新时显示灰色 "–" 而不是问号图标。
  - 支持把文件夹**拖入侧栏**完成登记（`.dropDestination(for: URL.self)`）。
  - 副本较多（> 8 个）时提供筛选框、置顶或手动排序；右键菜单增加"复制本地路径""复制仓库地址""在终端中打开"。
  - 正在执行操作的副本在行内显示小进度指示，配合 UI-08。
- **验收**：在 860pt 高的窗口中，侧栏至少能完整显示 10 个副本；每行都能看出分支。

#### UI-08 去掉全局交互锁，按工作副本和操作类型限定（P1）

- **现象**：`isInteractionBlocked = isBusy || hasBlockingPresentation`，而 `isBusy` 只要有任何
  `activeOperation` 就为真，包括 `.refreshing` 和 `.checkingRemote`（`SvnDockStore.swift:370-378`）。
  文件列表整体 `.disabled(store.isInteractionBlocked)`（`StatusListView.swift:262`），命令栏、右键菜单也都依赖它。
  更新/提交时侧栏导航也被锁住（`SvnDockStore.swift:354-368`）。
- **影响**：大工作副本刷新几秒钟、检查服务器十几秒时，用户无法选择文件、查看 Diff；更新副本 A 时无法浏览副本 B。
  对于一个以"多工作副本"为卖点的客户端，这是核心体验问题。
- **建议**：
  - 把"忙"状态改为按工作副本记录：`operations: [WorkingCopyID: SvnDockOperation]`。Core 侧已经有按 UUID
    串行的 `WorkingCopyOperationScheduler`，UI 只需要对齐这个粒度。
  - **只读操作永不阻塞**：选择、Diff、历史、复制路径、在 Finder 中显示。
  - **写操作**只对正在被修改的副本禁用；刷新、检查服务器期间允许选择与查看（结果返回后用已有的请求 ID
    机制丢弃过期结果）。
  - 确认弹窗等 `hasBlockingPresentation` 仍保持模态，这一点不变。
- **验收**：更新副本 A 时可以切换到 B 并查看 Diff；刷新进行中可以滚动和选择列表；同一副本上不能同时发起两个写操作
  （已有回归测试需要保持通过，并补充"只读操作在忙碌时可用"的新测试）。

#### UI-09 Diff 阅读体验（P1）

- **现象**（`DiffContentView.swift`）：
  1. 每行是独立的 `Text` + `.textSelection(.enabled)`（`:611-616`），**无法跨行选择**，只能用"复制完整差异"按钮。
  2. 没有字词级高亮（截图 2 中只改了几个字符的行整行着色）。
  3. 每行 `.padding(.vertical, 3)`（`:569`、`:588`）+ `.lineSpacing(3)`（`:613`），行高约为原生文本视图的 1.4 倍。
  4. 长行强制自动换行，续行不保留缩进（截图 2），且没有开关。
  5. 代码区是带边框的圆角卡片并有 16pt 外边距（`:295-298`），与外层面板形成双层边框。
  6. 没有语法高亮（P2）。
- **建议**：
  - 短期（SwiftUI 内）：行内边距降到 1pt，去掉 `lineSpacing`；代码区贴边显示，只保留一条分隔线；
    增加"自动换行"开关（`@AppStorage("diff.wraps")`），关闭时整个文档水平滚动；开启时续行使用悬挂缩进
    （缩进量 = 该行前导空白宽度）。
  - 字词级高亮：在 `DiffPresentation`（已在后台 `Task.detached` 中构建）里，为成对的删除/新增行计算
    基于 token 的 LCS 差异（仅当两行长度都 ≤ 1,000 字符时计算，超限退化为整行着色），
    渲染时用 `AttributedString` 给差异片段加深底色。
  - 中期：用 `NSTextView`（TextKit 2）或 `NSTableView` 实现 Diff 渲染器，支持跨行选择、
    "复制旧版本/新版本选中内容"、更好的大文件性能；`DiffRawTextView`（`:637-679`）可以作为起点。
  - 语法高亮放到 P2，可以先做 Java/Swift/JS/TS/XML/JSON 的轻量正则高亮。
- **验收**：可以拖选多行并复制（并排模式下只复制一侧）；截图 2 中 `Year` → `Code` 这类改动有字词级高亮；
  同等窗口高度下可见行数比现在多 ≥ 25%；关闭换行后长行不再折行。

#### UI-10 Diff 与提交详情工具条（P1）

- **现象**：提交详情窗口有两组外观相同的 ↑/↓（文件导航 `HistoryRevisionView.swift:286-299`；
  变更块导航 `DiffContentView.swift:427-454`）；工具条按钮统一套 `SvnDockButtonStyle`，每个都是 34pt 带边框方块
  （`DiffContentView.swift:327`）；字号控件常驻占位（`:369-411`）。
- **建议**：
  - 文件导航用"上一个/下一个文件"（例如 `chevron.left`/`chevron.right` 或带文字），变更块导航用 `arrow.up`/`arrow.down`
    加 "1/2"，两组之间有明确分隔和不同的 help 文案。
  - 按钮改为无边框图标按钮（UI-06 的 `SvnDockToolbarIconButton`）。
  - 字号移入"显示"菜单：⌘+ / ⌘− / ⌘0（恢复 12pt）；工具条只保留一个 `⋯` 菜单（换行、字号、复制补丁）。
  - 增加快捷键：⌥⌘↓ / ⌥⌘↑ 下一处/上一处变更；⌃⌘↓ / ⌃⌘↑ 下一个/上一个文件（在菜单中可见）。
- **验收**：两组导航一眼可区分；工具条高度 ≤ 36pt；快捷键出现在菜单中且可用。

#### UI-11 历史面板：常规窗口下直接展示详情（P1）

- **现象**：右栏高度低于 `700 + 扩展区` pt 时进入紧凑模式（`HistoryInspectorView.swift:62-65`），默认窗口
  高 860pt，减去标题栏、命令栏、头部、标签条和底栏后，右栏通常只有 550–600pt，所以**几乎总是紧凑模式**：
  只显示列表和底部"查看所选提交"按钮（`:251-263`，截图 3）。紧凑模式下单击后还要等待
  `NSEvent.doubleClickInterval`（约 0.5 秒）才切换到详情（`:336-345`），感觉迟钝。
  `HistoryRevisionView` 内部还有第二个紧凑阈值 560pt（`HistoryRevisionView.swift:30`）。
- **建议**：
  - 常规布局采用主从结构：上方提交列表（默认 160–200pt，可拖动并记住位置）+ 下方"变更文件 + Diff"。
    右栏宽度 ≥ 900pt 时可以改为左右分栏。
  - 紧凑阈值下调到约 440pt（列表最小 120 + 详情最小 300），完成 UI-04 后可用高度会明显增加。
  - 去掉双击等待：单击立即在下方显示详情；双击打开独立窗口（`primaryAction` 已能区分）。
  - 默认选中第一条记录并加载其详情。
- **验收**：1400×860 窗口中，打开历史标签后不需要额外点击即可看到所选提交的变更文件和 Diff；单击提交到出现详情无可感知延迟。

#### UI-12 提交详情的变更路径列表（P1）

- **现象**：`HistoryChangedPathRow`（`HistoryRevisionView.swift:365-393`）显示完整仓库路径并中间截断，公共前缀重复。
- **建议**：
  - 行内显示**文件名**（正文色）+ **父目录**（次要色，头部截断 `.truncationMode(.head)`）；
  - 计算所有路径的公共前缀，在列表上方显示一次；
  - 提供"按目录分组"的树形视图（复用 UI-15 的树组件）；
  - 动作徽标与 UI-03 一致（`A` `M` `D` `R`，复制/移动用独立符号）。
- **验收**：在 400pt 宽的列表中，截图 2 的每一行都能看到完整文件名和最后两级目录。

#### UI-13 检查器：合并"信息"标签，压缩文件头（P1）

- **现象**：Diff 标签在宽度 ≥ 820pt 时右侧已有"文件信息"侧栏（`InspectorView.swift:213-219`、`:453-552`），
  与"信息"标签（`:555-638`）内容大部分重复；文件头部约 130pt（`:353-379`，46pt 图标 + 17pt 标题 + 元数据行 +
  上下各 20pt 内边距）；`arrow.triangle.branch` 被用来表示 "BASE → 工作副本"（`:392`），而同一图标在文件树中
  表示"已切换分支的子树"（`StatusListView.swift:751`），语义冲突。`reveal()`/`copyPath()` 在三个视图中各写了一遍
  （`InspectorView.swift:542-551`、`:625-637`、`StatusListView.swift:923-928`）。
- **建议**：
  - 标签只保留"差异 / 历史"，文件信息放进标签条右侧 `ⓘ` 弹层或可折叠抽屉；窄窗口下也能访问。
  - 文件头压缩为一行（约 44pt）：20pt 图标、14pt semibold 文件名、次要色父路径、状态徽标、
    `⋯` 菜单（在 Finder 中显示、复制路径、查看历史、在独立窗口中打开）。
  - "BASE → 工作副本"改用 `arrow.left.arrow.right` 或纯文字；删除重复的"只读预览"提示。
  - 把 `reveal`/`copyPath`/`copy` 抽成一个共享的 `SvnDockFileActions` 帮助类型。
- **验收**：Diff 内容区上方 chrome ≤ 90pt（标签条 + 文件头 + Diff 工具条）；三个文件动作只有一份实现。

#### UI-14 底部操作记录栏只在需要时出现（P1）

- **现象**：`OperationRecordBar`（`OperationRecordPopover.swift:4-62`）常驻，无记录时显示"本次运行暂无……"。
- **建议**：无记录时隐藏整条栏，改为 toolbar 中的一个时钟图标（有失败或待确认时加徽标）；操作完成后显示 3–5 秒的
  非模态提示（"ProjectA 更新完成"），失败提示保留直到用户查看。
- **验收**：启动后没有操作时，窗口底部不显示空状态栏；失败或待确认记录仍然显眼。

#### UI-15 树组件、选中样式与 500 行上限（P1）

- **现象**：
  - 展开/折叠由自定义 `Button` + `collapsedPaths` 实现（`StatusListView.swift:541-576`），不支持 ←/→ 键展开/折叠、
    键入选择等原生行为。
  - `SvnDockListSelectionStyle`（`SvnDockListSelectionStyle.swift:31-79`）沿 SwiftUI 私有视图层级向上找到
    `NSTableView` 并设置 `selectionHighlightStyle = .none`，再由各行自己绘制选中背景；每次行更新都会
    `DispatchQueue.main.async` 一次。这依赖未公开的实现细节，并且丢失了原生的"窗口失去焦点时选中变灰"效果。
  - 状态列表只渲染前 500 项（`SvnDockStore.swift:8-9`），需要"再显示 500 项"和单独的"选择全部 N 项"按钮。
- **建议**：
  - 长期方案：用 `NSOutlineView`（`NSViewRepresentable`）实现状态树和提交路径树，获得原生键盘导航、键入选择、
    拖拽、虚拟化和选中样式；行视图只接收值类型数据。
  - 过渡方案：SwiftUI `List(rows, children: \.children, selection:)`，并把行改为不观察 Store（见 UIP-01）。
  - 行渲染足够轻之后取消 500 行上限，至少把上限提高到 5,000。
  - 删除 `SvnDockListSelectionStyle` 的视图层级遍历。
- **验收**：←/→ 可以折叠/展开目录；2,000 行以上的列表可以一次性滚动浏览；窗口失去焦点时选中行显示非活动样式。

#### UI-16 键盘快捷键补齐（P1）

现有：⌘N 检出、⌘O 添加、⌘R 刷新、⌘U 更新、⌘↩ 提交、⌘K 搜索、⇧⌘F 提交 Diff 放大
（`SvnDockApp.swift:214-275`、`SvnDockRootView.swift:253`、`CommitSheet.swift:498`）。

建议新增（都要出现在菜单栏中，便于发现）：

| 动作 | 建议快捷键 |
| --- | --- |
| 查看历史 | ⌘Y |
| 检查服务器 | ⇧⌘R |
| 切换检查器标签（差异/历史） | ⌘1 / ⌘2（或 ⌥⌘1 / ⌥⌘2，避免与副本切换冲突） |
| 上一个/下一个工作副本 | ⌥⌘[ / ⌥⌘] |
| 下一处/上一处变更 | ⌥⌘↓ / ⌥⌘↑ |
| 下一个/上一个文件（提交详情、提交面板） | ⌃⌘↓ / ⌃⌘↑ |
| 在独立窗口查看 Diff | ⌘D |
| 添加所选（svn add） | ⌥⌘A |
| 还原所选（带确认） | ⌥⌘Z |
| 复制路径 | ⌥⌘C（与 Finder "拷贝路径名"一致） |
| 在 Finder 中显示 | ⌥⌘R |
| Diff 字号 | ⌘+ / ⌘− / ⌘0 |

#### UI-17 提交面板（P2）

- **现象**：面板最大 1100×900（`CommitSheet.swift:117-118`），高度 < 860pt 时进入紧凑模式；头部有渐变圆形图标与阴影
  （`:157-207`），摘要区是 3 张装饰卡片（`:228-262`）；提交说明编辑框只有 76/104pt 高（`:300`）；
  没有最近提交说明、模板等常见功能。说明内容每输入一个字符就把整个草稿（包含全部勾选路径）编码成 JSON 写入
  `UserDefaults`（`:126`、`:780-798`）。
- **建议**：
  - 放宽最大尺寸（至少 `maxWidth: .infinity` 跟随父窗口），摘要压缩为一行文字。
  - 说明编辑框默认 ≥ 140pt，可拖动调整；提供"最近说明"菜单（每个副本保留最近 20 条）和
    `tsvn:logtemplate`/`svn:log-template` 等模板属性支持（可选）。
  - 草稿持久化加 300–500ms 防抖，关闭面板时再强制写一次（性能项见 UIP-03）。
  - 去掉装饰性渐变和阴影（UI-06）。
- **验收**：在 2,000 个变更、连续输入时，主线程不出现可感知卡顿；最近说明可一键填入。

#### UI-18 冲突处理（P2）

- **现象**：`ConflictReviewSheet` 固定 960×600（`ConflictReviewSheet.swift:56`），不能调整大小；只支持整文件策略
  （working / mine-full / theirs-full / base，`SvnDockModels.swift:59-75`），没有外部合并工具入口。
- **建议**：面板可调整大小（最小 960×600）；在设置中配置外部 Diff/Merge 工具（FileMerge `opendiff`、
  Beyond Compare、Kaleidoscope、VS Code），在冲突审阅和 Diff 中提供"用外部工具打开"；后续可以评估
  `mine-conflict`/`theirs-conflict`（按冲突块选择）。
- **验收**：可以从冲突审阅面板打开外部三方合并工具，合并后返回并重新核验冲突状态（沿用现有核验流程）。

#### UI-19 本地状态自动刷新（P2）

- **现象**：App 内没有 FSEvents 监听，也不会在 App 重新激活时刷新（仅设置页监听了 `didBecomeActive`）。
  在 IDE 中改完代码切回 SvnDock，列表是旧的，必须按 ⌘R。
- **建议**：为当前选中的工作副本建立 FSEvents 监听（排除 `.svn/` 和已忽略目录），1–2 秒防抖后增量刷新；
  App 激活时如果状态早于 N 秒则自动刷新；提供设置开关。注意大副本的刷新成本，刷新期间不能阻塞 UI（依赖 UI-08）。
- **验收**：在外部编辑器保存文件后 3 秒内列表更新，且不打断当前选择和 Diff 阅读。

#### UI-20 文案与可发现性（P2）

- "显示全部差异 ⌄"（`StatusListView.swift:411`）读起来像一个动作；改为"差异：全部 ⌄"，激活筛选时显示可清除的标签。
- "目录树"（`:501`）看起来像控件但不是；要么提供真正的"树形/平铺"切换（2,000 个变更时按路径排序的平铺列表很有用），
  要么删除。
- 禁用按钮说明原因：例如"提交"在只有未纳管文件时禁用，`help` 显示"没有可提交的变更；未纳管文件需要先添加"。
- 大量多句说明文字（冲突横幅、缺失横幅、多选检查器、忽略提示等）压缩为一句话 + `help`；与安全相关的完整说明
  保留在确认对话框里。

#### UI-21 本地化与可访问性（P2）

- 所有界面字符串都直接写成中文字面量，没有 String Catalog；ROADMAP 中计划的英文界面需要先完成字符串抽取。
  `Text("…")` 字面量可以被 Xcode 自动抽取，但 Store/模型里拼出来的 `String`（大量错误消息、确认文案）需要改为
  `String(localized:)`。
- 主题色是固定十六进制值，没有"增强对比度"变体；`NSColor(name:dynamicProvider:)` 可以按
  `.accessibilityHighContrastAqua` / `.accessibilityHighContrastDarkAqua` 返回更高对比度的颜色。
- 自定义树行的展开状态没有以 disclosure 语义暴露给 VoiceOver（只有"展开目录/收起目录"按钮标签），
  改用原生 outline 后可以一并解决。
- 字号下限：当前有多处 9–10pt 文本（`StatusListView.swift` 7 处、`SvnDockRootView.swift` 3 处等），
  按 DESIGN.md（正文与元数据 12–13pt）统一，最小不低于 11pt。

### 2.4 UI 层性能问题

#### UIP-01 行视图观察整个 Store（P1）

- **现象**：几乎所有视图都 `@ObservedObject var store: SvnDockStore`，包括每个文件树行
  `StatusTreeEntryRowView`（`StatusListView.swift:717-718`），行内只是为了判断是否选中（`:766`）和构建右键菜单。
  Store 是 `ObservableObject`，任何一个 `@Published` 变化（搜索输入、操作记录、远程状态、Diff 文本……）
  都会让所有可见行重新求值。
- **建议**：行视图只接收值（`entry`、`isSelected`、`depth`、`canExpand`、`expanded`）和闭包；右键菜单通过
  `contextMenu(forSelectionType:)` 在列表级构建。中期把 Store 迁移到 `@Observable`（macOS 14 已支持
  Observation，可以按属性追踪依赖），并配合 ARCH-01 拆分。
- **验收**：在 Instruments 的 SwiftUI 模板中，在搜索框输入时文件行的 body 求值次数明显下降（记录前后数据）。

#### UIP-02 状态树每次 body 求值都重建（P1）

- **现象**：`statusTree`、`statusTreeRows` 是计算属性（`StatusListView.swift:527-576`），每次 body 求值都会重新
  拆路径、建字典、按 `localizedStandardCompare` 排序；`primaryAction` 闭包（`:253`）和"全部收起"按钮（`:504`）又各重建一次；
  每行的 `childCount` 再做一次 `reduce`（`:586`）。
- **建议**：把树和扁平化后的行缓存到一个视图模型中，以（条目版本号、展开集合、合并空目录开关）为 key 失效；
  条目数较大时在后台构建（与 `DiffPresentationModel` 的做法一致）。
- **验收**：选择变化、hover、搜索框聚焦等无关更新不再触发树重建（可用计数器或 signpost 验证）。

#### UIP-03 提交草稿每次按键写盘（P1）

见 UI-17。`persistDraft()` 在每次 `message` 变化时编码全部勾选路径并写 `UserDefaults`（`CommitSheet.swift:126`、`:780-798`），
还会对 `committableEntries` 做一次过滤。2,000 个勾选项时，每个按键都在主线程上编码约 2,000 条路径。
建议防抖并在关闭时强制保存。

#### UIP-04 用 GeometryReader 决定整体布局（P2）

`DiffInspector`（`InspectorView.swift:200`）、`HistoryInspectorView`（`:20`）、`HistoryRevisionView`（`:26`）、
`CommitSheet`（`:70`）都用包裹全部内容的 `GeometryReader` 切换布局，任何尺寸变化都会导致整棵子树重新布局，
而且多个阈值互相嵌套（700pt / 560pt / 860pt / 820pt）。建议改用 `ViewThatFits`，或只在需要尺寸的位置读取
（`onGeometryChange`），并把阈值集中定义、写进 DESIGN.md。

### 2.5 设计系统调整建议【需改 DESIGN.md】

| 项目 | 当前 | 建议 |
| --- | --- | --- |
| 强调色用途 | 选中、链接、主按钮、标签、**已修改状态** | 仅用于选中、焦点、主操作、链接 |
| 状态色 | App 与 Finder 不一致 | 采用 UI-02 的统一表，App 与 Finder 共用映射 |
| 字号 | 9–21pt 混用，多处 9–10pt | 标题 13pt（toolbar 原生）、文件标题 14pt、正文 13pt、元数据 12pt、最小 11pt；徽标字母 10–11pt bold；代码 12pt mono |
| 代码行高 | 约 1.9× 字号（内边距 + 行间距） | 约 1.35× 字号 |
| 分段控件 | 5 种样式 | 1 个 `SvnDockSegmentedControl` |
| 图标按钮 | 带边框 34pt 方块 | 无边框 28pt，hover/pressed/disabled 三态 |
| 横幅 | 多行大卡片 | 单行 `SvnDockBanner`（info / warning / error），可收起 |
| 阴影与渐变 | 标签、分段、提交头部、文件夹图标、侧栏、命令栏 | 文档区内全部去除；主按钮可保留极轻阴影 |
| 文件类型图标 | 树里是字母方块（`StatusTreeFileIcon`），检查器里是 SF Symbols 方块（`SvnDockFileIcon`） | 统一为一个 `FileTypeIcon`，按扩展名映射，同时用于树、检查器和提交列表 |
| 布局阈值 | 700 / 560 / 860 / 820pt 分散在各视图 | 集中定义为常量并写入 DESIGN.md |

---

## 3. 架构与状态层

### 3.1 规模概况

| 文件 | 行数 | 说明 |
| --- | ---: | --- |
| `SvnDockApp/Store/SvnDockStore.swift` | 3,925 | 159 个函数、约 150 个属性、**65 个 `@Published`**、11 个带副作用的 `didSet`；`ObservableObject` |
| `SvnDockApp/Store/CoreSvnDockService.swift` | 2,150 | 单个 actor，承担全部 SVN 调用与结果加工 |
| `SvnDockApp/Views/StatusListView.swift` | 964 | 状态列表、树、右键菜单 |
| `SvnDockApp/Views/CommitSheet.swift` | 874 | 提交面板 |
| `SvnDockCore/FinderCommandQueueCoordinator.swift` | 1,235 | Finder 命令状态机 |

### 3.2 问题清单

#### ARCH-01 拆分 `SvnDockStore` 并迁移到 Observation（P1）

- **现象**：约 25 个视图类型持有 `@ObservedObject var store`，包括每个文件树行（500+ 个实例）、
  `SvnDockCommands`（`SvnDockApp.swift:215`）和菜单栏内容。App 结构体以 `@StateObject` 持有 Store
  （`SvnDockApp.swift:6`），并在 `body` 中读取 `store.finderBadgeStatusMessage`（`:60`），
  所以 App body 和所有 Scene 也会跟着重新求值。任何写入（搜索框每个按键、每次点击选择、差异分类批次……）
  都会触发全局 `objectWillChange`；`@Published` 在写入相同值时也会触发（如 `SvnDockStore.swift:2989`、`:1713`、`:3016`）。
- **建议拆分**（先保留 `SvnDockStore` 作为门面，逐个迁出，每一步都能独立通过回归测试）：

  | 新类型 | 迁入内容 |
  | --- | --- |
  | `WorkspaceStore` | `workingCopies`、`selectedWorkingCopyID`、远程状态、Finder 角标状态、登记/移除/检出、检查服务器 |
  | `StatusListStore` | `statusSnapshot`、筛选/搜索/缺失明细、已筛选与已显示条目、忽略项、目录展开状态、`rebuildStatusPresentation`、缓存的树行（UIP-02） |
  | `DifferenceFilterController` | `differenceKindsByID`、`hiddenDifferenceEntryIDs`、分类任务（ARCH-07） |
  | `SelectionStore` | `selectedEntryIDs`、缓存的 `selectedEntries`（ARCH-02）、Finder 选中目标 |
  | `InspectorStore` | 检查器标签、Diff 状态、11 个 `history*` 字段与历史加载、修订详情/Diff |
  | `OperationCoordinator` | `activeOperation`（改为按副本记录，UI-08）、操作记录、错误展示、`perform`、各类 `confirm*`/`execute*`、`refreshAfterMutation` |
  | `FinderCommandRouter` | `SvnDockStore.swift:2049-2226` 与 `:3185-3668`，约 700 行 |
  | `CommitStore` | 提交面板展示、Finder 认领、`executeCommit`、草稿存储 |

- **迁移顺序建议**：① `FinderCommandRouter`（边界最清晰、行数最多）→ ② `InspectorStore`（历史/Diff）→
  ③ `OperationCoordinator`（同时完成 ARCH-06、ARCH-08）→ ④ 其余。每个新类型直接用 `@Observable`，
  视图中用 `@Bindable` 绑定。
- **验收**：`SvnDockStore.swift` < 1,000 行；文件树行不再持有任何 Store；全部回归测试通过；在 Instruments 中
  记录拆分前后搜索输入时的 body 求值次数。

#### ARCH-02 `selectedEntries` 每次读取都要排序（P1）

- **现象**：`selectedStatusEntries(where:)`（`SvnDockStore.swift:2866-2873`）每次调用都做 compactMap + filter +
  按路径排序。它在 `SvnDockCommands.body`（`SvnDockApp.swift:263`）和**每一行**的 `.contextMenu` 构建闭包
  （`StatusListView.swift:777`，该闭包在 body 求值时立即执行）中被调用。点击"选择全部 N 项"
  （`selectAllFilteredStatusEntries`，`SvnDockStore.swift:2692`）后，每次界面刷新约等于 500 次对全部选中项的排序。
- **建议**：在 `selectedEntryIDs` 的 `didSet` 中更新有序缓存；行视图只用 `selectedEntryIDs.contains`；
  右键菜单改为列表级 `contextMenu(forSelectionType:)` 按需构建。
- **验收**：选中 10 万项后切换选中、打开右键菜单都没有可感知卡顿。

#### ARCH-03 Finder 路由在主线程上做 O(N×P) 路径匹配（P1）

- **现象**：`selectEntries(forAbsolutePaths:)`（`SvnDockStore.swift:3653-3668`）和 `exactEntry`（`:3612-3621`）
  对快照中的每个条目都构造 `URL` 并 `standardizedFileURL`，再对最多 4,096 个命令路径做线性前缀扫描。
  10 万条目时，一条 Finder 命令就要数百毫秒，多路径选择时可能卡住数秒。
- **建议**：在后台构建快照时同时生成"标准化路径 → 条目 ID"索引；后代匹配使用排序后的前缀区间查找。
- **验收**：10 万条目、100 个 Finder 路径的路由在 50ms 内完成（加一个基准或回归检查）。

#### ARCH-04 元数据刷新失败会清空仓库身份（P1）

- **现象**：`let metadata = try? await service.refreshWorkingCopyMetadata(...)` 失败时，`repositoryURL`、
  `repositoryUUID`、`revision` 会被写回 `nil`（`SvnDockStore.swift:668-673`、`:1447-1452`）。随后
  `CoreSvnDockService.reviewedCommitWorkingCopy`（`CoreSvnDockService.swift:683-686`）会抛出
  `repositoryIdentityChanged`，在下一次刷新成功前，提交都被一个具有误导性的错误阻止；头部也会显示
  "仓库地址尚未读取"。启动时 `try? await loadInfo`（`CoreSvnDockService.swift:47`）同样静默失败，
  并且对所有已登记副本**串行**执行 `svn info` 后才显示界面。
- **建议**：失败时保留旧值并显示非阻塞警告；启动时先用缓存的元数据显示界面，再并发（限制并发数）刷新 `svn info`。
- **验收**：模拟一次 `svn info` 失败，提交仍可用（或给出准确原因）；10 个副本时启动到可交互的时间不随副本数线性增长。

#### ARCH-05 Finder 集成可能被静默禁用（P1）

- **现象**：`try? FinderCommandQueueCoordinator(...)` 和 `try? FinderBadgeRefreshRequestStore(...)`
  （`SvnDockStore.swift:237-242`）把构造错误变成 `nil`；之后 `handleFinderURL` 直接返回（`:2054`），
  角标刷新也不会启动（`:588`）。对一个以 Finder 集成为卖点的 App，右键菜单的所有命令都会变成无反应，且没有提示。
- **建议**：保留错误，在设置页和主窗口显示持久状态（例如侧栏底部的警告行或横幅），并提供"重试/查看详情"。
- **验收**：人为让共享目录不可写时，界面明确提示 Finder 集成不可用及原因。

#### ARCH-06 操作闸门用轮询实现（P1）

- **现象**：`perform`（`SvnDockStore.swift:2656-2668`）、`waitForFinderRoutingToFinish`（`:3326-3336`）、
  `processFinderCommand`（`:2114-2123`）每 50ms 轮询一次，`prepareFinderQueueIfNeeded`（`:486-493`）每 20ms 一次。
  结果是每一跳最多增加 50ms 延迟、等待者之间没有先后顺序、有弹窗时会无限期地周期性唤醒。
  一个具体问题：`.checkingRemote` 期间侧栏可以切换（`:362`），但新选中副本的状态读取会在 `perform` 中一直等到
  网络检查（`svn status -u`，无法取消）结束，新副本在此期间一直是空白。
- **建议**：用基于 continuation 的 actor FIFO 互斥/队列替换轮询；远程检查支持取消；与 UI-08 一起改为按副本加锁
  （Core 的 `WorkingCopyOperationScheduler` 已经是按 UUID 串行，可以直接复用其语义）。
- **验收**：远程检查进行中切换到另一个副本，新副本状态立即开始加载；回归测试中不再需要轮询等待。

#### ARCH-07 差异分类成本高且频繁从头开始（P2）

- **现象**：启用"隐藏仅换行符/空白变化"后，每个已修改文件需要 4–6 个 `svn` 进程，每个都要获取调度器和跨进程
  `flock`（`CoreSvnDockService.swift:489-562`）。`apply()`（`SvnDockStore.swift:2879`）和任何非远程操作
  （`:115-117`）都会丢弃全部结果并从头开始；每 16 项一批，每批都从整个字典重建 `hiddenDifferenceEntryIDs`、
  重新筛选全部条目并发布 `selectedEntryIDs`（`:3005-3018`、`:3028-3072`）。
- **建议**：以"路径 + mtime/size/inode"为 key 缓存分类结果，增量更新；批次结果合并为增量集合运算。
- **验收**：刷新一个已分类过的副本时，只对变化文件重新分类。

#### ARCH-08 更新、提交、刷新、清理无法取消（P1）

- **现象**：视图用不保存句柄的 `Task {}` 启动这些操作（`WorkingCopySidebar.swift:64`、`:101`、`SvnDockApp.swift:231-270`、
  `SvnDockMenuBarView.swift:68`），Store 也不保存句柄（只有检出有 `checkoutTask`）。因此 Store 中
  "已取消 → 结果不确定"的分支（例如 `:851`、`:1004`、`:1407`）实际上走不到，几分钟的更新无法停止。
- **建议**：`OperationCoordinator` 持有当前操作的 `Task`，暴露 `cancelActiveOperation(for:)`；
  在 `SvnDockTransferProgressView` 中加"停止"按钮。提交的取消要沿用现有的"结果不确定、保留草稿、先检查仓库历史"
  语义，并在按钮上给出相应提示。
- **验收**：大副本更新时可以点击停止；停止后状态刷新，操作记录标明"已取消/待确认"。

#### ARCH-09 `SvnDockStatusEntry.id` 每次访问都重新拼接（P2）

- **现象**：`var id: String { "\(workingCopyID.uuidString)::\(relativePath)" }`（`SvnDockModels.swift:208`），
  每次访问都格式化 UUID 并分配字符串，而它被用在全选、提交选择、差异分类、Finder 路由、草稿保存等主线程热路径上。
- **建议**：在初始化时存储一次（`let id: String`），或者在单个快照范围内直接用 `relativePath` 作为键。
- **验收**：用 10 万条目做一次全选 + 提交选择的基准，记录前后耗时。

#### ARCH-10 提交草稿存储（P2）

- **现象**：草稿以 JSON 编码的路径集合写入 `UserDefaults.standard`（`CommitDraftStore.swift:46-66`），
  每次按键都写（UIP-03）；只在提交成功后删除（`SvnDockStore.swift:1013`），停止管理副本时不清理（`:758-788`），
  会遗留孤立的键；键名带 `v1` 但没有迁移路径。
- **建议**：防抖保存；改存到 Application Support 下的单独文件；停止管理时清理；为未来的格式变化预留迁移逻辑。

#### ARCH-11 损坏的登记文件会让 App 启动即崩溃（P1）

- **现象**：`coreWorkingCopies = Dictionary(uniqueKeysWithValues:)`（`CoreSvnDockService.swift:55`）在 ID 重复时会触发
  运行时 trap；而 `FinderSharedStore.validate`（`SvnDockCore/FinderSharedContracts.swift:877-882`）只检查路径是否为绝对路径，
  不检查 ID 唯一性。另外 schema 版本采用严格相等比较（`:888-891`），未来升级版本号后旧 App 会直接加载失败，没有迁移。
- **建议**：改用 `Dictionary(_:uniquingKeysWith:)` 并记录冲突；在 `validate` 中检查 ID 和路径唯一性，发现问题时隔离坏记录
  并提示用户；为 schema 定义向前兼容策略（例如允许读取更低版本并迁移）。
- **验收**：手工构造重复 ID 的 `registered-roots.json`，App 能启动并提示修复。

#### ARCH-12 状态结果加工阻塞服务 actor（P2）

- **现象**：释放锁后，`CoreSvnDockService` 对每个条目做 `resourceValues` 文件属性读取、多次构造 `fileURL`，`relativePath()`
  每次都重新标准化根路径，最后按 `localizedStandardCompare` 排序（`CoreSvnDockService.swift:175-198`、`:1441-1494`、
  `:1940-1950`，`SvnDockModels.swift:341`）。这些工作不在主线程，但都在同一个 actor 上，Diff、历史、角标请求要排在约 10 万次系统调用之后。
- **建议**：把映射放进 `nonisolated static` 函数或独立任务；把根路径组件提到循环外。

#### ARCH-13 弹窗状态分散、Store 不变量依赖视图（P2）

- **现象**：12 个 `isPresenting*` 布尔值 + `presentedError` + 8 个 `pending*` 可选值（`SvnDockStore.swift:126-151`），
  `hasBlockingPresentation`（`:412-426`）必须把它们全部列出；Finder 认领的收尾依赖 `SvnDockRootView` 中的
  `.onChange(of: isPresenting…)`（`SvnDockRootView.swift:48-81`），选择变化后的重新加载也由视图驱动（`:43-47`）。
  **可能的问题**（未复现）：主窗口未打开时（例如从菜单栏发起更新后，`SvnDockStore.swift:787`）处理队列，
  设置了一个没有视图负责展示的确认弹窗，Finder 认领会停在 `awaitingUser`，`perform` 的调用者会一直等待。
- **建议**：用单一的 `enum ActivePresentation` 表示当前弹窗；选择变化后的加载由 Store 自己触发；
  没有主窗口时先打开主窗口再展示确认。

#### ARCH-14 错误反馈不一致（P2）

- `present()`（`SvnDockStore.swift:3158`）只有一个错误槽：例如冲突处理失败（`:1617`）会被随后刷新失败的错误覆盖（`:1658` → `:2678`），
  操作记录里虽然保留了，但弹窗里看不到。
- 停止管理失败沿用 `.loading` 类型，标题显示为"载入失败"（`:747`、`:780`）。
- 副本在操作中途被停止管理时，`refreshAfterMutation` 返回 `nil`（`:1438`），会被当作"已核验"。
- **建议**：错误排队展示或合并；为每类操作定义准确的标题；`refreshAfterMutation` 区分"已核验"与"无法核验"。

#### ARCH-15 重复代码与无效接口（P2）

- Finder 认领的前后处理在 6 条执行路径中复制粘贴（`SvnDockStore.swift:963-1010`、`:1263-1305`、`:1366-1403`、
  `:1578-1626`、`:1933-1973`、`:3864-3878`），可以抽成一个 `withFinderClaim { }` 包装。
- `path(_:isInside:)` 有 4 份实现（Store、CoreSvnDockService、Mock、SvnDockCore），应只保留 Core 中的一份。
- 元数据回写代码重复（`:668`、`:1447`，同 ARCH-04）。
- `SvnDockServicing.swift:90-180` 为约 17 个方法提供了"不支持"的默认实现，新的服务或测试替身即使缺功能也能编译通过；
  建议删除默认实现，或拆分为更小的协议。
- 已不再使用的旧协议重载（`history`、不带进度的 `update`/`commit`）可以删除。
- 文件动作（在 Finder 中显示、复制路径）在视图中重复 3 次（见 UI-13）。

#### ARCH-16 本地化准备（P2）

- Store/Models/App 中约 413 处带中文的字符串字面量（`SvnDockStore.swift` 161 行、`CoreSvnDockService.swift` 53 行、
  `SvnDockModels.swift` 39 行），没有任何 `String(localized:)` / `LocalizedStringResource`，没有 `.xcstrings`，
  `CFBundleDevelopmentRegion` 为 `zh_CN`。
- 确认文案在 Store 中用插值拼接（如 `:1342`、`:1899`）；搜索会匹配本地化后的 `status.displayName`（`:3129`），
  界面语言切换后搜索结果会变化；服务层返回界面文字（`CoreSvnDockService.swift:168`）。
- **建议**：服务层只返回结构化错误，展示文字统一在视图层或专门的格式化器中生成；引入 String Catalog。

#### ARCH-17 测试可维护性（P2）

- 测试通过 Store 的公开/`@testable` 接口工作，XCTest 包装与 `SmokeMain` 共用静态 `*RegressionChecks` 函数（这一点很好）。
- 但 Store 的体量导致：12 个手写的完整 `SvnDockServicing` 替身；14 个复制粘贴的 `waitUntil` 帮助函数，每 1–5ms 轮询、
  超时 5–15 秒，测试依赖时序；每个测试都要构造整个 Store，无法单独测试历史分页或 Finder 路由。
- **建议**：随 ARCH-01 拆分后为各子 Store 写单元测试；提供一个可配置的 `FakeSvnDockService` 基类；
  把 `waitUntil` 合并为一个共享帮助函数，并逐步用可等待的事件替代轮询。

#### ARCH-18 其他（P2，可能存在）

- **已停用的副本 ID 可能被复活**：`coreWorkingCopy(for:)`（`CoreSvnDockService.swift:1413-1428`）会重新插入未知或已停用的 ID，
  与 `:347-350` 的防护矛盾；actor 重入时 `loadRegisteredWorkingCopies`（`:55`）可能覆盖其间新增的登记。需要补测试确认。
- 忽略项排序做了两次：服务层（`CoreSvnDockService.swift:1253`）和 Store 主线程（`SvnDockStore.swift:1679-1681`）。
- 500 条显示上限按状态优先级截取后再组织成树，目录可能只显示部分子项，`itemCount` 也只反映已显示的行（与 UI-15 一起解决）。

---

## 4. Core、Finder 扩展与 Agent

> 标注【已复现】的条目已在临时仓库中用 svn 1.14.5 + macOS 26.6 实际复现（复现用的仓库已删除）；
> 标注"可能"的条目是根据代码推断，需要先写测试确认。

#### CORE-01 路径被静默转换为 NFD，SVN 找不到以 NFC 存储的文件（P0）【已复现】

- **现象**：`safePaths`（`SvnDockCore/SVNCommandBuilder.swift:563-583`）用
  `URL(fileURLWithPath:)…standardizedFileURL.pathComponents` 生成相对目标路径，Foundation 返回的组件是 NFD 形式
  （输入 NFC 的 `café`，输出为 NFD）。argv 和 `--targets` 文件都受影响。SVN 按字节精确匹配路径，用 NFD 参数访问以 NFC
  存储的节点会报 `W155010/E200009 node … not found`。
- **影响**：受影响文件的所有按路径操作都会失败：提交、添加、还原、删除、info、解决冲突、diff、log、propset，以及
  `normalizedLocalPaths` 和提交前检查。受影响的文件名包括带重音的拉丁字母、韩文、带浊点的日文假名、CJK 兼容汉字等，
  通常来自 Windows 或 Linux 上的提交。常用汉字本身不受影响。
- **建议**：包含关系检查可以在组件上按规范等价比较，但**传给 svn 的必须是调用方原始拼写（或 SVN 报告的拼写）**，
  不要把 Foundation 文件 URL 的输出直接交给 svn。
- **验收**：新增回归测试，用 NFC 命名的文件（如 `café.txt`、韩文文件名）完成添加 → 提交 → 修改 → diff → 还原 全流程。

#### CORE-02 提交说明没有声明编码（P0）【已复现】

- **现象**：提交说明通过 `--file /dev/stdin` 传入，没有 `--encoding UTF-8`（`SVNCommandBuilder.swift:178-182`；
  `setIgnore` 在 `:427-428` 同样如此）。进程环境里设置的 `LC_ALL=en_US.UTF-8`（`:445`）不能覆盖用户配置。
- **影响**：如果 `~/.subversion/config` 设置了 `log-encoding = GBK`（旧的中文环境中常见），svn 会把 UTF-8 字节当作 GBK 解释。
  复现中 `中文提交` 被**永久**写入仓库为 `涓枃鎻愪氦`，事后无法修复，只能修改修订属性。
- **建议**：提交与 `propset --file` 一律加 `--encoding UTF-8`。
- **验收**：在 `log-encoding = GBK` 的配置下提交中文说明，`svn log --xml` 读回的说明与输入一致。

#### CORE-03 用户的 `diff-extensions` 配置会改变 SvnDock 的 Diff（P1）【已复现】

- **现象**：`.diff` 与 `.revisionDiff`（`SVNCommandBuilder.swift:262`、`:321`）只传了 `--internal-diff`，没有 `-x`，
  所以 `[helpers] diff-extensions` 仍然生效。配置为 `-u -b` 时，仅空白变化的文件输出为空，界面显示"没有文本差异"。
  `.localDifference` 已经显式传了 `--extensions`。
- **建议**：两处都显式传 `-x -u`。
- **验收**：在 `diff-extensions = -u -b` 配置下，仅空白变化的文件仍能显示 Diff。

#### CORE-04 文件名含 `;` 时误报"已切换目标"，提交被阻止（P1）【已复现】

- **现象**：`SVNSelectedCommit.swift:135-137` 比较 `targetInfo.url == rootURL.appendingPathComponent(target)`。
  SVN 会把 `;` 编码为 `%3B`，Foundation 保留原字符；在 24 个 ASCII 标点中只有 `;` 不一致。`file://` 仓库还存在 NFC/NFD 差异。
- **建议**：比较解码后的仓库相对路径，或使用 `svn info --xml` 的 `<relative-url>`。
- **验收**：文件名包含 `;` 的文件可以正常提交。

#### CORE-05 上游已删除或移动的文件无法查看历史（P1）【已复现】

- **现象**：`log -r HEAD:1 <wcpath>`（`SVNCommandBuilder.swift:372-374`）在节点于 HEAD 已不存在、而工作副本尚未更新时，
  返回 `E160013 File not found`；App 没有回退（`SvnDockApp/Store/CoreSvnDockService.swift:604`）。
- **建议**：遇到 E160013/E195012 时改用 `BASE:1` 或该节点最后存在的修订重试，并在界面上说明"该文件在仓库最新版本中已不存在"。
- **验收**：对一个上游已删除、本地未更新的文件打开历史，能看到其历史记录。

#### CORE-06 GBK/GB18030 编码的文件 Diff 显示为乱码（P1）

- **现象**：`standardOutputString` 以有损方式按 UTF-8 解码（`ProcessRunner.swift:89-95`），App 再把结果交给
  `UnifiedDiffParser.parse(String)`（`CoreSvnDockService.swift:470`、`:653`），非 UTF-8 字节会变成替换字符 `�`。
  未纳管文件的只读预览也只支持 UTF-8（界面显示"暂不支持此文本编码"）。对中文用户的老项目（GBK 源码、属性文件）影响很大。
- **建议**：先严格按 UTF-8 解码，失败时回退到 GB18030（或用户在设置中选择的编码，也可以按文件扩展名设置）；
  按字节切分行，再逐行解码。界面上显示实际使用的编码，并允许临时切换。预览同样支持 GB18030。
- **验收**：GBK 编码的 Java/properties 文件在 Diff 和预览中都能正确显示中文。

#### CORE-07 在 Swift 并发共享线程池上执行阻塞的文件锁（P1）

- **现象**：阻塞的 `flock(LOCK_EX)` 在 actor 内执行（`FinderSharedContracts.swift:920`、`FinderCommandQueueCoordinator.swift:1003`）。
  角标锁在持有期间要解码、压缩、编码并写入最大 8 MB 的 JSON（`FinderSharedContracts.swift:477-585`、`:660-695`）。
  多个工作副本同时刷新时，可能占满所有异步任务共用的线程。
- **建议**：像 `CrossProcessWorkingCopyLock` 那样非阻塞轮询 + `Task.sleep`，或者把这部分工作移到专用串行队列。

#### CORE-08 角标快照不具备扩展性，Finder 在主线程解码（P1）

- **现象**：
  - 每次刷新都重写包含所有副本的整个文档，并以 pretty-printed + sorted keys 输出（`FinderSharedContracts.swift:844`）。
  - 每个绝对路径作为键出现 3 次（`entries`、`entryOwners`、`directEntries`，`:99-109`）；估算约 2–2.5 万条目就会碰到 8 MB 上限，
    之后每次写入都会进入排序 + 重新编码的压缩循环（`:663-692`），Finder 开始丢角标。
  - App 每 10 秒刷新一次每个被观察的副本（`SvnDockStore.swift:621`）。
  - Finder 扩展在主线程解码文件并重新标准化所有路径，既在 5 秒定时器中，也在 `menu(for:)` 中同步执行
    （`FinderSync.swift:57-61`、`:87`；`SharedContainer.swift:252-275`、`:411-436`）。右键菜单可能因此出现明显延迟。
- **建议**：紧凑编码；按副本拆成独立文件并使用相对路径；每个副本只记录一个 owner；Finder 在后台解码后再原子替换内存中的快照。
- **验收**：5 万条目的副本在 Finder 中仍有角标；右键菜单弹出时间不随快照大小增长。

#### CORE-09 ProcessRunner 的线程使用在高并发下可能卡死（P2，可能）

- 每个子进程占用 3 个全局 GCD 线程（`waitUntilExit` + 两个管道读取，`ProcessRunner.swift:179`、`:323-334`、`:346`）。
  约 20 个 svn 进程并发时（多个副本同时刷新），GCD 的线程上限可能使读取线程无法运行，子进程阻塞在写满的管道上，全部无法结束。
- 即使通过 `onOutput` 流式接收，完整 stdout 仍然保存在内存中（`:397-401`），例如 10 万文件的检出。
- **建议**：改为事件驱动读取（`DispatchSource` / `readabilityHandler`）；为流式场景提供不保留输出的选项。

#### CORE-10 认证、证书与 Agent 失败分类（P1）

- 所有命令都带 `--non-interactive`，但没有 `--trust-server-cert-failures`，也没有任何凭据界面：自签名的企业证书和需要密码的仓库会直接失败，
  用户必须先去终端里手动接受证书或保存密码。这在企业内网 SVN 中很常见，但界面上只显示原始错误。
- Agent 把启动后的所有 svn 失败都送进 `command-uncertain`，只记录退出码（`SvnDockCoreAdapter.swift:63-69`、
  `FinderCommandQueueProcessor.swift:323-336`），包括在任何修改发生之前就确定失败的情况：认证（E215004）、连接（E170013）、
  证书（E230001）、工作副本被锁（E155004）。
- App 中没有任何地方列出 `command-uncertain` 或 `command-dead-letter`，回执也从不清理。
- **建议**：
  - 识别这些错误码，在界面上给出针对性的引导（例如"服务器证书未被信任：请在终端执行 `svn info <URL>` 并选择永久接受"，
    附复制命令按钮）。是否提供应用内凭据输入（例如 `--password-from-stdin` + 钥匙串）属于产品决策，
    需要与"SvnDock 不接收或保存密码"的现有原则一起评估。
  - Agent 把上述确定性失败归类为"已拒绝（附原因）"而不是"结果不确定"，并报告给 App。
  - 在设置或诊断页中列出待确认/死信命令，提供查看与清除；为回执设置保留策略。

#### CORE-11 其他性能与正确性问题（P2）

| 位置 | 问题 | 建议 |
| --- | --- | --- |
| `FinderBadgeBuilder.swift:29-32`、`:54-61` | 每个条目构造 3 次 `fileURL`；每个变更条目都向上遍历到根并分配 URL，O(变更数 × 深度)，没有提前退出 | 复用 URL；已标记的祖先直接停止 |
| `SVNXMLParser.swift:421-436` | 每个条目调用一次 `fileExists`，会跟随符号链接：指向目录的受版本控制的符号链接被报告为目录；10 万文件就是 10 万次 stat | 使用 `lstat` 语义，或改由 `svn status --verbose` 的 kind 信息判断 |
| `FinderExtension/SharedModels.swift:268-278`、`:299-318` | 约 2,048 项的列表上做线性 `removeAll`/`filter` 并分配 `URL.path`，每次角标请求和发布都在主线程执行 | 改用 `Set`/字典 |
| `SVNProgress.swift:117-148` | 每个进度路径在 stdout 排空线程上、持有投递锁时执行 3 个正则 | 预编译、批量处理或移出锁 |
| `SVNExecutableLocator.swift:21-45` | 没有用户设置（`Docs/Architecture.md:194` 说应当有）；App 与 Agent 可能选到不同的 svn；不检查 svn 版本，而 `wcroot-abspath`、`--show-copies-as-adds` 等需要较新的客户端 | 设置页增加 svn 路径与版本显示；低于最低版本时提示 |
| `WorkingCopyOperationScheduler.swift:30-44` | 没有单命令超时（可能）：一个挂起的网络操作会阻塞该副本之后的所有操作，直到用户取消 | 网络操作设置可配置超时，配合 ARCH-08 的取消 |
| `FinderCommandDispatcher.swift:45-49` vs `FinderCommandQueueCoordinator.swift:201`、`:281-284` | Finder 不限制选择数量，但 Core 拒绝超过 256 KB 的命令文件并直接放入死信（约 2–3 千个路径） | Finder 侧限制或分批，并提示用户 |
| `ProcessRunner.swift:196` | `.status`、`.diff`、`.log`、`.resolve`、`.properties` 没有 targets 文件回退，超过 4,096 个参数直接报错 | 统一支持 `--targets` |
| `CoreSvnDockService.swift:1389-1393` | 构建器不能设置 `outputByteLimit`，App 逐字段重建 `ProcessInvocation`，新增字段会被静默丢弃 | 在构建器中支持该选项 |

#### CORE-12 结构与重复（P2）

- **契约类型重复 3 份**：`FinderExtension/SharedModels.swift` 重新声明了 `RegisteredRoot(sDocument)`、`BadgeKind`、
  `FinderCommandKind`、`FinderCommandRequest`（对应 Core 的 `FinderCommand`）；`portableSignedDirectory` 原样复制
  （`SharedContainer.swift:155-182` vs `FinderSharedContracts.swift:267-296`）；`SvnDockAgent/AgentModels.swift:4-21`、`:75-93`
  又有一份（`AgentRegisteredRoot`、`AgentTimestamp`），尽管 Agent 已经导入了 Core。唯一的兼容性保证是一个手写 JSON 夹具
  （`FinderSharedContractsTests.swift:65`）。**建议**拆出一个无其他依赖的小型契约模块，三方共用。
- **旧接口绕过队列状态机，只在测试中使用**：`FinderSharedStore.enqueue`、`loadCommands`、`loadCommand`、`removeCommand`、
  `writeBadgeSnapshot`、`loadBadgeSnapshot`（`FinderSharedContracts.swift:382-398`、`:631-648`、`:697-802`）。其中
  `removeCommand` 修改 `command-queue` 时不持有 `command-state.lock`。`UnconfiguredFinderCommandExecutor` 未被使用。建议删除或标记为仅测试可用。
- **包含关系检查只做字面比较**：`SVNCommandBuilder.swift:563-578` 不解析符号链接，而 `Docs/Architecture.md` 写的是构建器会解析；
  实际上每个调用方各自实现了一遍（`SVNSelectedCommit.swift:142-149`、`SVNMissingDeletion.swift:134-150`、`SVNAdditionUndo.swift:141-150`、
  `AgentCommandValidator`）。建议集中到一个函数，或者更新文档说明真实的分层。

---

## 5. 工程化：构建、测试、CI 与文档

### 5.1 本次实际运行结果

环境：macOS 26.6.2（arm64），`xcode-select` 指向 Command Line Tools（Swift 6.3.3），另装有 Xcode 27.1；svn 1.14.5（Homebrew）。

| 命令 | 结果 | 耗时 | 警告 |
| --- | --- | --- | --- |
| `swift build`（debug） | 通过，105 个构建步骤 | 24.8 s | 0 |
| `bash Scripts/test-app-regressions.sh` | 通过（约 40 组检查） | 246 s（`swiftc -O` 编译约 84 s，运行 162 s） | 0 |
| `bash Scripts/test-finder-regressions.sh` | 通过（32 个测试） | 34.7 s | 0 |
| `swift run SvnDockCoreSmoke` | 通过（审查环境中需要加 `--disable-sandbox`） | 18.5 s | 0 |
| 同上，加 `SVNDOCK_TARGETS_INTEGRATION=1`（与 CI 相同） | 通过 | 22.0 s | 0 |
| `swift test`（Command Line Tools） | 失败：38 处 `no such module 'XCTest'`（已知环境限制） | 1.2 s | — |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` | 通过：244 个 XCTest（Core 132、App 82、Finder 30） | 221 s（最慢的 `testRealSVNDataSafety` 41 s） | 1 处：`SvnDockCoreTests/FinderCommandQueueCoordinatorTests.swift:617` weak 变量从未修改 |

> 本机装有 Xcode 时，后续 agent 可以用 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` 跑完整 XCTest。

### 5.2 问题清单

#### ENG-01 版本号与发布节奏（P1）

- 版本号只在 `project.yml:20-21` 定义（`MARKETING_VERSION 0.4.1`、`CURRENT_PROJECT_VERSION 12`），自 `c5e1afe` 以来的
  42 个提交（其中 9 个 `feat`）都没有变化。
- `release.yml:3-4` 对**任意分支的每次 push** 都发布；而 `AGENTS.md` 要求每次修复后都推送。两者叠加，每个修复都会产生一个公开预发布：
  目前有 19 个 `build-*` 标签，安装包都叫 `SvnDock-0.4.1-{arm64,x64}.dmg`，构建号都是 12，用户只能靠标签或 `SvnDockSourceRevision` 区分。
  版本相同的多个副本也可能让 LaunchServices/pluginkit 无法判断该用哪个 Finder 扩展（可能是 README 要求"只保留一个安装副本"的原因）。
- **建议**：`CFBundleVersion` 由 `git rev-list --count` 或 CI 运行号生成；每次正式发布递增 `MARKETING_VERSION`；
  `release.yml` 只在 `main` 或版本标签上触发。

#### ENG-02 CI 覆盖缺口（P1）

- `FinderBadgePresentationTests.swift:158-260` 中有两个测试被 `#if SVNDOCK_LOCAL_SIGNED_BUILD` 包裹，`swift test` 时会被编译掉
  （32 个中只运行 30 个），而 CI 不运行 `test-finder-regressions.sh`，所以这两个测试**从未在 CI 中运行**。
- `PortableDirectoryTests.swift` 被 `#if SVNDOCK_PORTABLE_SIGNED_BUILD` 包裹；便携构建检查只在 `release.yml` 中运行，PR 的 `ci.yml` 不跑。
- Command Line Tools 下使用的两个测试脚本从未在 CI 中运行，可能悄悄失效。
- 多个环境变量控制的集成测试路径从未在 CI 中启用：`SVNDOCK_INTEGRATION_WC`、`SVNDOCK_RESOLVE_WC`、`SVNDOCK_HISTORY_WC`、
  `SVNDOCK_MISSING_DELETE_INTEGRATION`。
- XcodeGen 工程（计划中的正式签名路径）从未在 CI 中生成或构建；其 scheme 只包含 `SvnDockCoreTests`（`project.yml:136`、`:143`）。
- **建议**：增加一个 CI 任务运行两个脚本和便携构建检查；增加 `xcodegen generate && xcodebuild build` 任务；在 CI 中用临时 svn 仓库启用集成测试。

#### ENG-03 测试需要手工三处同步，已经出现漂移（P1）

- App 的每个检查要注册 3 次：`*RegressionChecks.swift`（静态函数）、`*RegressionTests.swift`（XCTest 包装）、`SmokeMain.swift`。共 39 对。
- **已经漂移**：`ConflictReviewRegressionChecks.bulkReplacementSelection`（`56cafb1` 新增）只在 `run()` 中被调用，
  XCTest 包装（`ConflictReviewRegressionTests.swift`）中没有对应方法，因此 CI 从未运行它。
- `test-finder-regressions.sh:45-83` 硬编码了全部 32 个测试名，并用 `sed` 去掉 `import XCTest`，新增的测试方法会被静默跳过。
- `test-app-regressions.sh:23-31` 用 `swiftc` 重新编译 `Models/*`、`Store/*` 和 22 个视图文件中的 2 个，并链接 SwiftPM 内部目录
  `.build/release/SvnDockCore.build/*.o`。
- 重复的测试辅助代码：39 个文件各自定义 `check()`，14 个定义 `waitUntil`，12 个手写 actor 实现 54 个方法的 `SvnDockServicing` 协议。
- **建议**：先补上 `bulkReplacementSelection` 的 XCTest 包装（P0 级别的小修复）；中期迁移到 Swift Testing（`@Test`）。
  本机 Command Line Tools 中带有 `Testing.framework`，`swift test` 可能无需 Xcode 即可运行（需验证），这样可以删除两个脚本和三处注册；
  抽出共享的测试辅助文件（见 ARCH-17）。

#### ENG-04 没有任何 UI 层测试（P1，UI 重构的前置条件）

- `ViewsRegressionChecks` 只测试视图模型；没有 XCUITest、快照或 `ImageRenderer` 测试，没有任何测试会渲染 SwiftUI 视图；
  已有的 26 个 `.accessibilityIdentifier` 没有被任何测试使用。
- **建议**：在开始 §6 阶段 1–2 之前，先为主窗口、提交面板、提交详情窗口建立基于 `MockSvnDockService.preview()` 的
  `ImageRenderer` 快照（浅色/深色各一份），作为视觉回归基线；关键流程（选择文件 → 查看 Diff → 打开提交面板）补充 XCUITest。

#### ENG-05 Swift 语言模式不一致（P2）

`Package.swift:85` 为 `swiftLanguageModes: [.v5]`，`project.yml:22` 为 `SWIFT_VERSION 5.0`；CI 和脚本却强制
`-swift-version 6 -warnings-as-errors`。日常 debug 构建和 `swift test` 看不到 Swift 6 诊断。发布构建已经能在 Swift 6 模式下通过，
建议切换到 `.v6`（测试目标可能需要少量修改）。

#### ENG-06 构建脚本重复（P2）

- Finder 扩展 `.appex` 用手写 `swiftc` 组装，而不是 SwiftPM 目标；文件列表在 `build-release-app.sh:71-76`、
  `build-local-signed-app.sh:505-510` 和 `test-finder-regressions.sh`（子集）三处硬编码。
- 版本号分别用 Python 正则（`build-release-app.sh:92-97`）和 `awk`（`build-local-signed-app.sh:99-102`）从 `project.yml` 解析。
- `build-local-signed-app.sh` 有 643 行手写的事务与回滚逻辑。
- **建议**：抽出共享的 `Scripts/lib/common.sh`（版本读取、源文件列表、签名）；源文件列表由 SwiftPM 目标或单一清单文件生成。

#### ENG-07 `dist/` 命名混乱、持续增长（P1，影响每次 agent 打包）

- `du -sh dist` 为 102 MB，共 15 个目录。没有脚本决定目录名：`build-release-app.sh` 只输出 `<out>/SvnDock.app`，
  目录名和 ZIP 名都由 agent 按 `AGENTS.md` 手工决定，于是同时存在 `SvnDock-0.4.1-<sha>-arm64`（8 个）和
  `SvnDock-0.4.1-arm64-<sha>`（7 个）两种命名；内容也不统一（ZIP + `SHA256SUMS`、只有 ZIP、只有 App、带 `Verification.md`）。
- **建议**：新增 `Scripts/package-dist.sh`，固定命名为 `dist/SvnDock-<version>-<sha>-<arch>/`，内含 App、`ditto` 生成的 ZIP、
  `SHA256SUMS`，并自动完成架构、签名、内嵌修订号和解压后签名的校验；提供保留最近 N 个的清理选项。同步修改 `AGENTS.md` 要求使用该脚本。

#### ENG-08 构建来源与可复现性（P2）

`build-release-app.sh:98` 直接嵌入 `git rev-parse HEAD`，不检查工作区是否干净，带未提交修改的构建也会带上一个"干净"的 SHA；
本机构建脚本不嵌入修订号。没有 `SOURCE_DATE_EPOCH`，也没有重复构建比对（可能不是逐字节可复现）。
**建议**：工作区不干净时在修订号后加 `-dirty` 或直接拒绝；两种构建都嵌入修订号。

#### ENG-09 签名与公证（P2，已有文档说明）

只有 ad-hoc 签名（`codesign --sign - --timestamp=none --options runtime`），没有公证；macOS 15+ 上每个下载的预发布包都需要在
系统设置中"仍要打开"。扩展依赖一个指向用户目录的临时例外 entitlement（`Packaging/LocalFinderExtension.entitlements`）。
`project.yml` 中的 Developer ID 路径未经验证。与 ROADMAP 的"发布准备"一致，按计划推进即可。

#### ENG-10 文档过期或不一致（P2）

- `CHANGELOG.md` 只有 `[Unreleased]` 和 `[0.3.0]`，而 README 和 `project.yml` 都是 0.4.1。
- `README.md` 缺少 `README.zh-CN.md` 中已有的 4 个文档入口（Commit-Command-Preview、Conflict-Review、Historical-File-Restore、
  History-Review）；`caca98b` 只更新了中文 README，违反 `CONTRIBUTING.md` 第 5 条。
- `README.md:273-279` 把 `Scripts/` 描述为"本地 App 组装脚本"（实际有 8 个脚本），并漏掉了 `SvnDockAppTests/` 和 `FinderExtensionTests/`。
- README 称 Agent "已构建并测试"，但没有 Agent 测试。
- `ROADMAP.md:8`、`:11` 仍列着"添加应用图标"（`SvnDock.icns` 已存在）和"发布校验和"（`release.yml` 已经发布）。
- `Docs/GitHub-Releases.md:66-69` 的示例还是 0.3.0。
- `Docs/Architecture.md:194` 关于 svn 路径用户设置、以及构建器解析符号链接的描述与代码不符（见 CORE-11、CORE-12）。

#### ENG-11 CI 细节（P2）

`ci.yml:25` 使用未固定版本的 `actions/checkout@v5`（`release.yml` 固定了 SHA）；`ci.yml` 没有设置 `DEVELOPER_DIR`
（发布使用 Xcode 16.4，本地是 Xcode 27.1，后者才报出 §5.1 中的那条警告）；`brew install subversion` 未固定版本；没有 `.build` 缓存；
推送到 `main` 会在三个 macOS 任务中重复跑完整套件；只覆盖 macOS 15。

#### ENG-12 流程约定冲突（P2）

`AGENTS.md` 要求每次修复直接提交、打包到 `dist/` 并推送当前分支，`CONTRIBUTING.md` 要求建分支并提 PR；`AGENTS.md` 要求用 `ditto`
生成 ZIP，而 `build-local-signed-app.sh:576` 用的是 `zip -X`（目前 bundle 中没有符号链接，所以暂时无害）。
建议明确两份文档的适用对象（自动化 agent vs 外部贡献者），并统一 ZIP 工具。

#### ENG-13 仓库卫生（P2，整体良好）

- 没有被跟踪的 `.DS_Store` 或 `.vscode`（已忽略），共 258 个被跟踪文件。
- 最大的被跟踪文件是 `SvnDock.icns`（847 KB）；图标源文件存了多份（iconset、内容相同的 `SvnDockIcon.png`、icns、svg）。
- `Docs/Audit-2026-09/CoreBenchmark.swift` 是没有任何构建会编译的 Swift 代码，容易过期。

本地化与可访问性的统计见 UI-21 与 ARCH-16：`SvnDockApp` 中有 1,027 行包含中文（视图 643 行），`FinderExtension` 36 行，
`SvnDockCore` 27 行（Core 中有面向用户的错误文案）；40 处测试断言直接匹配中文文案，做英文本地化前需要先把测试与文案解耦。
视图中 `.accessibilityLabel` 45 处、`.accessibilityHint` 1 处、`.help(` 67 处，而 `Button(` 有 118 处、`Image(systemName` 66 处；
`CheckoutSheet`、`CommitCommandPreviewSheet`、`FileRestoreSheet`、`SideBySideDiffWindow` 等 7 个视图文件既没有标签也没有 help。

---

## 6. 分阶段实施路线图

> 每个阶段结束时都应满足：`swift build` 无警告、App/Finder 回归脚本与 Core smoke 全部通过、按 `AGENTS.md` 完成提交
> （功能与缺陷修复还需打包并推送）。涉及界面的阶段请附上浅色/深色模式截图，与本文 §2.1 的截图对比。

### 阶段 0：快速修复（约 0.5–1 天，低风险）

| 条目 | 内容 |
| --- | --- |
| UI-01 | 修订号格式化 |
| ARCH-11 | 登记文件 ID 重复时不再崩溃 |
| ARCH-05 | Finder 集成初始化失败时给出提示 |
| ARCH-04 | 元数据刷新失败时保留旧值 |
| UI-14 | 空的操作记录栏隐藏 |
| UI-20 | 禁用按钮说明原因、"显示全部差异"改名 |
| UIP-03 / ARCH-10 | 草稿保存防抖、停止管理时清理草稿 |
| CORE-01 | 传给 svn 的路径保留原始 Unicode 拼写（NFC 文件名） |
| CORE-02 | 提交说明与属性写入加 `--encoding UTF-8` |
| CORE-03 | `diff` / `revisionDiff` 显式传 `-x -u` |
| CORE-04 | 文件名含 `;` 时的切换目标误报 |
| CORE-05 | 上游已删除文件的历史回退 |
| ENG-03（第一步） | 补上 `bulkReplacementSelection` 的 XCTest 包装 |
| ENG-07 | `Scripts/package-dist.sh` 统一打包命名与校验（后续 agent 每次打包都会用到） |

### 阶段 1：视觉体系（约 2–3 天）【先改 DESIGN.md】

| 条目 | 内容 |
| --- | --- |
| ENG-04 | **先做**：主窗口、提交面板、提交详情窗口的 `ImageRenderer` 快照基线（浅色/深色） |
| UI-02 | 统一状态色（含 Finder 角标与设置图例；先确认"已添加"颜色方案） |
| UI-03 | 文件树行：正文色文件名、单字母徽标、继承状态去重 |
| UI-06 | `SvnDockSegmentedControl`、`SvnDockToolbarIconButton`、`SvnDockBanner`；移除阴影和渐变 |
| UI-21（字号部分） | 最小字号 11pt |
| §2.5 | 更新 `DESIGN.md` 与 `StatusVisuals.swift` 的 token |

### 阶段 2：布局重构（约 3–5 天）

| 条目 | 内容 |
| --- | --- |
| UI-04 | 原生 toolbar + `searchable` + subtitle；删除自定义命令栏、压缩头部、合并筛选行 |
| UI-05 | 去除重复入口 |
| UI-07 | 侧栏紧凑行、分支显示、拖入登记 |
| UI-13 | 检查器两个标签 + 信息弹层；一行文件头；文件动作去重 |
| UI-11 | 历史主从布局、降低紧凑阈值、去掉双击等待 |
| UI-12 | 提交路径列表显示文件名 + 父目录、公共前缀 |

### 阶段 3：状态层与性能（约 1–2 周，按子项分多次提交）

| 条目 | 内容 |
| --- | --- |
| UIP-01 / ARCH-02 | 行视图不再观察 Store；`selectedEntries` 缓存 |
| UIP-02 | 状态树行缓存/后台构建 |
| ARCH-01 | 按 §3 ARCH-01 的顺序拆分 Store，新类型使用 `@Observable` |
| ARCH-06 / UI-08 | 按副本的 FIFO 操作队列，去掉轮询和全局锁 |
| ARCH-08 | 操作取消 |
| ARCH-03 / ARCH-09 / ARCH-12 | Finder 路由索引、条目 ID 存储、状态加工移出 actor |
| UI-15 | 原生 outline 树、取消 500 行上限、删除选中样式 hack |
| CORE-06 | GBK/GB18030 Diff 与预览 |
| CORE-07 / CORE-08 | 文件锁不阻塞线程池；角标快照拆分、Finder 后台解码 |
| CORE-09 | ProcessRunner 事件驱动读取（先写并发压力测试确认） |
| CORE-10 | 认证/证书错误引导、Agent 失败分类、待确认/死信命令的可见性 |

### 阶段 4：Diff 与键盘体验（约 1 周）

| 条目 | 内容 |
| --- | --- |
| UI-09 | 行距、贴边、换行开关与悬挂缩进、字词级高亮；评估 TextKit 2 渲染器以支持跨行选择 |
| UI-10 | Diff/提交详情工具条与导航区分 |
| UI-16 | 快捷键补齐并在菜单中展示 |

### 阶段 5：功能补齐与长期项（按需排期）

| 条目 | 内容 |
| --- | --- |
| UI-17 | 提交面板：更大的编辑框、最近说明、模板 |
| UI-18 | 冲突面板可调整大小、外部合并工具 |
| UI-19 | FSEvents 自动刷新 |
| — | 历史服务端搜索（`svn log --search`，SVN ≥ 1.8），代替"仅筛选已载入记录" |
| — | 可选的定时检查服务器（默认关闭，保持"网络检查需明确触发"的原则） |
| UI-21 / ARCH-16 | String Catalog、英文界面、增强对比度、VoiceOver |
| ARCH-07 / ARCH-13 / ARCH-14 / ARCH-15 / ARCH-17 / ARCH-18 | 其余状态层改进 |
| CORE-11 / CORE-12 | 其余 Core 性能项、契约模块合并、删除旧接口 |
| ENG-01 / ENG-02 / ENG-05 / ENG-06 / ENG-08 ~ ENG-13 | 版本与发布节奏、CI 覆盖、Swift 6 模式、脚本去重、文档同步 |

---

## 7. 条目索引

> 供执行 agent 跟踪进度。完成一条后可以在自己的提交说明中引用编号（例如 `Refs: UI-01`）。

| 编号 | 标题 | 优先级 | 备注 |
| --- | --- | --- | --- |
| UI-01 | 修订号被千分位格式化 | P0 |  |
| UI-02 | 状态色语义统一 | P0 | 需改 DESIGN.md |
| UI-03 | 文件树行：去染色、徽标化、去重复 | P1 |  |
| UI-04 | 压缩纵向 chrome，把空间还给列表 | P1 | 需改 DESIGN.md |
| UI-05 | 去除重复入口 | P1 |  |
| UI-06 | 统一控件样式，移除装饰性阴影与渐变 | P1 | 需改 DESIGN.md |
| UI-07 | 侧栏：更紧凑、信息更有用 | P1 |  |
| UI-08 | 去掉全局交互锁，按工作副本和操作类型限定 | P1 |  |
| UI-09 | Diff 阅读体验 | P1 |  |
| UI-10 | Diff 与提交详情工具条 | P1 |  |
| UI-11 | 历史面板：常规窗口下直接展示详情 | P1 |  |
| UI-12 | 提交详情的变更路径列表 | P1 |  |
| UI-13 | 检查器：合并"信息"标签，压缩文件头 | P1 |  |
| UI-14 | 底部操作记录栏只在需要时出现 | P1 |  |
| UI-15 | 树组件、选中样式与 500 行上限 | P1 |  |
| UI-16 | 键盘快捷键补齐 | P1 |  |
| UI-17 | 提交面板 | P2 |  |
| UI-18 | 冲突处理 | P2 |  |
| UI-19 | 本地状态自动刷新 | P2 |  |
| UI-20 | 文案与可发现性 | P2 |  |
| UI-21 | 本地化与可访问性 | P2 |  |
| UIP-01 | 行视图观察整个 Store | P1 |  |
| UIP-02 | 状态树每次 body 求值都重建 | P1 |  |
| UIP-03 | 提交草稿每次按键写盘 | P1 |  |
| UIP-04 | 用 GeometryReader 决定整体布局 | P2 |  |
| ARCH-01 | 拆分 `SvnDockStore` 并迁移到 Observation | P1 |  |
| ARCH-02 | `selectedEntries` 每次读取都要排序 | P1 |  |
| ARCH-03 | Finder 路由在主线程上做 O(N×P) 路径匹配 | P1 |  |
| ARCH-04 | 元数据刷新失败会清空仓库身份 | P1 |  |
| ARCH-05 | Finder 集成可能被静默禁用 | P1 |  |
| ARCH-06 | 操作闸门用轮询实现 | P1 |  |
| ARCH-07 | 差异分类成本高且频繁从头开始 | P2 |  |
| ARCH-08 | 更新、提交、刷新、清理无法取消 | P1 |  |
| ARCH-09 | `SvnDockStatusEntry.id` 每次访问都重新拼接 | P2 |  |
| ARCH-10 | 提交草稿存储 | P2 |  |
| ARCH-11 | 损坏的登记文件会让 App 启动即崩溃 | P1 |  |
| ARCH-12 | 状态结果加工阻塞服务 actor | P2 |  |
| ARCH-13 | 弹窗状态分散、Store 不变量依赖视图 | P2 |  |
| ARCH-14 | 错误反馈不一致 | P2 |  |
| ARCH-15 | 重复代码与无效接口 | P2 |  |
| ARCH-16 | 本地化准备 | P2 |  |
| ARCH-17 | 测试可维护性 | P2 |  |
| ARCH-18 | 其他 | P2，可能存在 |  |
| CORE-01 | 路径被静默转换为 NFD，SVN 找不到以 NFC 存储的文件 | P0 | 已复现 |
| CORE-02 | 提交说明没有声明编码 | P0 | 已复现 |
| CORE-03 | 用户的 `diff-extensions` 配置会改变 SvnDock 的 Diff | P1 | 已复现 |
| CORE-04 | 文件名含 `;` 时误报"已切换目标"，提交被阻止 | P1 | 已复现 |
| CORE-05 | 上游已删除或移动的文件无法查看历史 | P1 | 已复现 |
| CORE-06 | GBK/GB18030 编码的文件 Diff 显示为乱码 | P1 |  |
| CORE-07 | 在 Swift 并发共享线程池上执行阻塞的文件锁 | P1 |  |
| CORE-08 | 角标快照不具备扩展性，Finder 在主线程解码 | P1 |  |
| CORE-09 | ProcessRunner 的线程使用在高并发下可能卡死 | P2，可能 |  |
| CORE-10 | 认证、证书与 Agent 失败分类 | P1 |  |
| CORE-11 | 其他性能与正确性问题 | P2 |  |
| CORE-12 | 结构与重复 | P2 |  |
| ENG-01 | 版本号与发布节奏 | P1 |  |
| ENG-02 | CI 覆盖缺口 | P1 |  |
| ENG-03 | 测试需要手工三处同步，已经出现漂移 | P1 |  |
| ENG-04 | 没有任何 UI 层测试 | P1，UI 重构的前置条件 |  |
| ENG-05 | Swift 语言模式不一致 | P2 |  |
| ENG-06 | 构建脚本重复 | P2 |  |
| ENG-07 | `dist/` 命名混乱、持续增长 | P1，影响每次 agent 打包 |  |
| ENG-08 | 构建来源与可复现性 | P2 |  |
| ENG-09 | 签名与公证 | P2，已有文档说明 |  |
| ENG-10 | 文档过期或不一致 | P2 |  |
| ENG-11 | CI 细节 | P2 |  |
| ENG-12 | 流程约定冲突 | P2 |  |
| ENG-13 | 仓库卫生 | P2，整体良好 |  |
