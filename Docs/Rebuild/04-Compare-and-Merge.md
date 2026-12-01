# 比较与合并

SvnDock 自己实现文本比较和三方合并，不调用任何外部比较工具，也不把 `svn diff` 的文本输出当作界面的数据来源。
`svn diff` 只用于：批量变更分类、属性差异、“复制补丁”。

## 1. 数据来源

比较视图比较的是**两份完整内容**：

| 场景 | 左 | 右 |
| --- | --- | --- |
| 本地更改 | `svn cat -r BASE <path>`（离线） | 工作文件字节 |
| 历史中的文件 | `svn cat <URL>@<rev-1>`（复制、移动时取来源路径与修订） | `svn cat <URL>@<rev>` |
| 修订间比较 | `svn cat <URL>@<A>` | `svn cat <URL>@<B>` |
| 更新结果 | 更新前的 BASE 内容（更新前按需缓存，或 `svn cat @旧修订`） | 更新后的 BASE 内容 |
| 冲突 | 三份：`prev-base-file`（基础）、`prev-wc-file`（我的）、`cur-base-file`（他们的） | |

有了完整内容，折叠与展开未更改区域、切换忽略选项、行内高亮、按块还原都在本地完成，不再调用 svn。

## 2. CompareKit 接口

```swift
public struct TextDocument: Sendable, Equatable {
    public enum Encoding: Sendable, Equatable { case utf8, utf8BOM, utf16LE, utf16BE, gb18030 }
    public enum LineEnding: Sendable, Hashable { case lf, crlf, cr }
    public enum DecodingError: Error, Sendable, Equatable { case binary }
    public struct LineEndingProfile: Sendable, Equatable {       // 各类行尾符的数量
        public var lf: Int, crlf: Int, cr: Int
        public var uniform: LineEnding?                          // 只出现一种时返回它
        public init(lf: Int = 0, crlf: Int = 0, cr: Int = 0)
    }
    public let lines: [Substring]            // 不含行尾符
    public let encoding: Encoding
    public let lineEndings: LineEndingProfile
    public let endsWithNewline: Bool

    public static func decode(_ data: Data, preferring: Encoding? = nil) throws(DecodingError) -> TextDocument
    public func encoded(lineEnding: LineEnding? = nil) -> Data   // nil 表示沿用原行尾符
}

public struct CompareOptions: Sendable, Hashable {
    public enum Whitespace: Sendable, Hashable { case exact, ignoreTrailing, ignoreAmount, ignoreAll }
    public var whitespace: Whitespace = .exact
    public var ignoreCase = false
    public var ignoreLineEndings = true       // 行尾符差异是否算作不同
    public init(whitespace: Whitespace = .exact, ignoreCase: Bool = false, ignoreLineEndings: Bool = true)
}

public enum LineDiff: Sendable {
    public struct Change: Sendable, Equatable {                  // 左 [a0, a1) 被右 [b0, b1) 替换
        public let left: Range<Int>, right: Range<Int>
        public init(left: Range<Int>, right: Range<Int>)
    }
    public struct Statistics: Sendable, Equatable {
        public let added: Int, removed: Int
        public init(changes: [Change])
    }
    public static func compare(_ left: TextDocument, _ right: TextDocument,
                               options: CompareOptions = .init()) -> [Change]
}

public enum InlineDiff: Sendable {                               // 成对行的词级差异，UTF-16 偏移
    public struct LinePair: Sendable, Equatable {
        public let left: Int?, right: Int?                       // 两侧文档中的零基行号
    }
    public static func linePairs(left: TextDocument, right: TextDocument, change: LineDiff.Change) -> [LinePair]
    public static func ranges(old: Substring, new: Substring, budget: inout Int) -> (old: [Range<Int>], new: [Range<Int>])
}

public struct SideBySideLayout: Sendable {
    public enum RowKind: Sendable, Equatable { case equal, changed, added, removed, folded(count: Int) }
    public struct Row: Sendable, Equatable { public let kind: RowKind; public let left: Int?; public let right: Int? }
    public let rows: [Row]                                       // 两侧行数恒等：缺的一侧为 nil（占位行）
    public let statistics: LineDiff.Statistics
    public init(left: TextDocument, right: TextDocument, changes: [LineDiff.Change], context: Int?)
    public func expanding(_ foldedRowIndex: Int, by count: Int?) -> SideBySideLayout
}

public struct UnifiedLayout: Sendable {                         // 单栏：块内删除行在前，新增行在后
    public typealias Row = SideBySideLayout.Row
    public let rows: [Row]
    public let statistics: LineDiff.Statistics
    public init(left: TextDocument, right: TextDocument, changes: [LineDiff.Change], context: Int?)
    public func expanding(_ foldedRowIndex: Int, by count: Int?) -> UnifiedLayout
}

public enum ThreeWayMerge: Sendable {
    public static func merge(base: TextDocument, mine: TextDocument, theirs: TextDocument,
                             options: CompareOptions = .init()) -> MergeDocument
}
```

### 2.1 解码

- 前 64 KiB 含 NUL 时视为二进制。对 BOM 或首选编码指明的 UTF-16，以对齐的 `0x0000` 码元判定。
- 有 BOM 时严格按它解码。无 BOM 时依次尝试首选编码、严格 UTF-8、严格 GB18030。首选 UTF-8 BOM 编码时，无 BOM 的 UTF-8 仍记作 `.utf8`。
  解码失败抛出 `.binary`，不做有损替换。
- 行按 `\r\n`、`\n`、`\r` 切分，同时统计各自数量。空文档有零行，末尾行尾符终止最后一行。
- `decode(d).encoded() == d` 对所有能解码的输入成立，包括混合行尾符。指定行尾符时改写已有行尾符，其余字节（包括 BOM）照原样写回。

### 2.2 行比较

- 算法：Myers O(ND)。每行按 `CompareOptions` 归一化后转成整数序列，先裁掉公共前缀和后缀。用 64 位散列查找行，
  散列相同时核对归一化文本的 UTF-8 字节及参与比较的行尾符。
- `.exact` 比较原文本。`.ignoreTrailing` 去掉行尾空白。`.ignoreAmount` 还把其余每串连续空白归一成一个空格。
  `.ignoreAll` 去掉所有空白。`ignoreCase` 按固定区域设置做 Unicode 大小写折叠。
- 预算：当编辑距离超过 `max(4096, (N + M) / 4)` 时放弃求精确最短脚本，把剩余区间作为一个整体替换返回。
- 后处理：把更改块在不改变结果的前提下滑动，使其边界尽量落在空行或缩进更浅的行上（可读性）。
- `ignoreLineEndings = false` 时，行尾符不同的行算作不同，包括末行有无行尾符的差异。为 true 时，文档级的行尾符差异只通过
  行尾符的样式和末行有无行尾符供界面显示横幅。单纯增删同样换行风格的行不显示横幅；
  逐行文本相同时还核对各行的行尾符，以识别总数相同但顺序不同的混合换行。

### 2.3 行内差异

- 仅对“替换”块计算行内范围。`linePairs` 接收对应两份文档的更改块，按顺序为行数相等的块配对。
  不等时从每行前 96 个字素簇采样，去除空白后用相邻字符重合度做顺序对齐。
  候选矩阵超过 16,384 对时改用有限向前搜索。配不上的行整行着色。
- 分词：字母数字下划线的连续串、空白的连续串、其余每个扩展字素簇（含每个汉字）各为一个词。
  词序列用同一个 Myers 实现比较，输出每侧行内的 UTF-16 范围。
- 单行超过 1,000 个扩展字素簇、或两行的总字素簇数超出剩余 `budget` 时，退化为整行着色。
  得以比较时按两行总字素簇数扣减共享预算。

### 2.4 布局

- `context == nil` 表示不折叠。否则每个更改块前后保留 `context` 行，其余连续未更改行折叠为一行 `folded(count)`；
  少于 `2 × context + 4` 行的间隔不折叠。文档两端只在邻接更改块的一端留上下文，负数按 0 处理。
- 两种布局接收两份文档对应的行比较结果。`left`、`right` 为零基源行号，折叠行记录两侧首个隐藏行号。
  `expanding` 从该处展开指定数量，`nil` 表示全部展开。并排布局按 `linePairs` 对齐替换块，单栏依次列出删除行与新增行。
- 行数统计 `+n −m` 直接由更改块的右、左范围长度分别求和，与 svn 无关。

## 3. 比较模型（SvnDockFeatures）

`CompareModel` 持有：两侧的 `ContentSource`、解码后的两份 `TextDocument`、当前 `CompareOptions`、上下文行数、
显示模式、计算好的布局、当前更改序号。内容加载和比较都在主线程之外；切换选项只重算比较，不重新读内容。

- 文件切换用 `LatestTask`：新选择到来即取消旧加载。文本比较之间切换时保留已挂载的控件，旧网格保持隐藏，
  新文件的布局安装后才重新显示网格。栏型相同时复用滚动视图和行号栏，替换承载新布局的 TextKit 文本视图。
- 工作文件的指纹（大小、修改时间、inode）变化时重新读取右侧并重算，保持第一可见行。
- “还原此块”：以左侧内容替换右侧对应行，按工作文件原有的编码与行尾符写回（`WorkingCopyEngine.revertHunk`），
  写前校验指纹；返回的 `UndoToken` 支持撤销一次。
- 特殊内容（新增、删除、二进制、仅属性、目录、过大）由 `CompareModel.Content` 的不同分支表示，界面按分支渲染。

## 4. 对齐文本网格（AlignedTextGridView）

比较和合并共用的 AppKit 组件，显示 2 或 3 栏。**对齐靠构造保证，不靠测量。**

不变量：

1. 每一栏的文档行数完全相同（缺行用占位行补齐，折叠行在每一栏占同一行号）。
2. 行高固定：段落样式的最小行高等于最大行高；中文、表情等回退字体不得改变行高。
3. 并排与合并模式下**不自动换行**，文本容器宽度不受限，超长行水平滚动。
4. 各栏垂直滚动严格同步；水平滚动同步。
5. 因此第 i 行在每一栏的纵坐标恒为 `i × 行高`，行背景按行号直接绘制，不查询排版。

实现约束：

- 每栏一个 `NSScrollView` + `NSTextView`（TextKit 1，允许非连续排版），只读、可选择。行号栏是独立的定宽视图，
  不占文本容器宽度。较长的并排画布在把 TextKit 接入视图前于后台完成排版，避免跳到远处行时用估算坐标；
  滚动画面只绘制可见行。
- 行背景（新增、删除、占位斜纹、折叠、自动合并、冲突、已解决）在文本视图的背景绘制阶段按可见行号范围绘制。
- 复制只复制所在栏的源文本：不含行号、占位行和折叠行。
- 折叠行可点击展开（全部或再展开 20 行），展开后保持视口锚点。
- 右侧概览标尺显示全部更改块的位置和当前视口，点击跳转。
- “合并”显示模式（单栏、删除在前新增在后）默认不换行，可从工具条开启自动换行。
  续行悬挂缩进到该行的缩进位置，背景覆盖同一源码行的所有续行。
- 字号变化、外观切换、窗口缩放都不得破坏上述不变量。

必须有的结构测试：任意行号在各栏的纵坐标相等；最长行的最后一个字符在滚动到最右时完整可见；
10,000 行文档滚动时每帧只处理可见行。

## 5. 三方合并

### 5.1 合并文档

```swift
public struct MergeDocument: Sendable {
    public enum Resolution: Sendable, Equatable {
        case mine, theirs, mineThenTheirs, theirsThenMine, base, custom([String])
    }
    public enum BlockKind: Sendable, Equatable {
        case unchanged                       // 三方相同
        case mineOnly                        // 只有我改了：自动取我的
        case theirsOnly                      // 只有对方改了：自动取对方的
        case sameChange                      // 双方做了相同的修改：自动
        case conflict(Resolution?)           // 双方都改且不同：需要决定
    }
    public struct Block: Sendable, Equatable {
        public private(set) var kind: BlockKind
        public let base: Range<Int>, mine: Range<Int>, theirs: Range<Int>
        public var resolution: Resolution? { get }           // 含自动块的手动编辑
    }
    public private(set) var blocks: [Block]
    public var unresolvedCount: Int { get }
    public mutating func resolve(_ blockIndex: Int, with resolution: Resolution)
    public mutating func resolveAll(with resolution: Resolution)             // 只作用于冲突块
    public func resultLines(markingUnresolved: Bool) -> [String]             // 未解决块可输出 svn 风格的冲突标记
}
```

算法是标准 diff3：分别求 `base→mine` 与 `base→theirs` 的行比较，沿 base 同步推进；两边都未触及的区间为 `unchanged`；
只被一边触及的为 `mineOnly` / `theirsOnly`；两边触及且重叠的区间合并为一个块，若两边结果逐行相同为 `sameChange`，
否则为 `conflict`。同一间隙的插入相互重叠，落在替换范围内部的插入也与该替换重叠。位于替换范围起止边界的插入独立处理。
相邻的冲突块合并。`options` 保留原调用签名，合并固定精确比较文本并忽略行尾符。结果行尾符按 §5.3 处理。

`resolve` 支持为任意块传入 `.custom`，其余选择用于冲突块。`resolveAll` 更新全部冲突块的选择。
`resultLines(markingUnresolved: true)` 用 `<<<<<<< .mine`、`||||||| .base`、`=======`、`>>>>>>> .theirs`
标记未解决块。参数为 `false` 时，未解决块暂时输出我的内容。

### 5.2 合并窗口

- 三栏使用对齐文本网格：左“我的”、中“结果”、右“他们的”。每个块在三栏占相同的行数
  （正文取三者中的最大值，其余用占位行补齐；需要放置控件时，三栏在块开头同时预留控件行）。
- 块的呈现：`mineOnly` 与 `theirsOnly` 用“自动合并”底色并在结果栏显示来源；未解决的冲突用冲突底色，
  结果栏在该块位置显示动作条（采用我的、采用他们的、两者 ▾、编辑…）；已解决的块用“已解决”底色，沟槽里显示对勾。
- “编辑…”在该块位置展开一个小的可编辑文本区，预填当前结果，确认后成为 `custom`。任何块（不只是冲突块）都可以这样改。
- “自由编辑”模式：结果栏切换为整份结果的可编辑文本（未解决的块带冲突标记），左右栏变为只读参考、不再逐行对齐。
  从自由编辑返回“按块解决”会丢弃自由编辑的修改，需确认。
- 导航：上一处 / 下一处冲突（⌥⌘↑ / ⌥⌘↓）；⌘1 采用我的，⌘2 采用他们的，⌘3 两者（我的在前）；⌘S 保存。
- 撤销 / 重做覆盖全部解决动作。关闭窗口时若有未保存的决定，询问是否放弃。
- 按块解决时复用未改动块的行，更新受影响的文本段、行号和行内控件。三栏沿用原本的文本视图与文档，
  视口以当前可见块为锚点，选择随未修改的文本移动。展开的未更改行可通过右键菜单折叠。

### 5.3 保存

1. 结果文本的编码取“我的”的编码；行尾符取**基础版本**的统一行尾符（没有统一行尾符时取“我的”的）。
   我的换行符混合时按结果行号沿用已有分隔符，超出时沿用最后一个分隔符；没有分隔符时使用 LF。
   按块结果沿用“我的”末行有没有行尾符，自由编辑以编辑框里实际输入的末行为准。
2. 在写车道内确认该路径仍处于同一个冲突（三份冲突文件的指纹未变、工作文件未被改动），否则中止并说明。
3. 原子写回工作文件（同目录临时文件加 `rename`，保留权限、扩展属性）。
4. 执行 `svn resolve --accept working <path>`，再读状态确认不再冲突。
5. 任何一步失败都如实报告；已写回但未能标记时，说明文件内容已是合并结果、还需要标记已解决。
   可重试标记。重试会先验证工作文件，仍处于冲突状态时也会核对各冲突副本。

### 5.4 非文本冲突

| 类型 | 处理 |
| --- | --- |
| 二进制文件 | 选择“保留我的”（`--accept mine-full`）或“使用他们的”（`--accept theirs-full`） |
| 属性冲突 | 对比冲突前、传入修订和当前工作副本的属性。逐属性选择我的值、他们的值或输入新值，写入后 `--accept working` |
| 树冲突 | 展示双方操作与选项后果。允许保留当前工作状态；对于仓库删除、工作副本保留了带历史的新增普通文件这一情况，也允许确认撤销新增并删除该文件 |

### 5.5 同一路径的多类冲突

依次显示文件内容、属性和树冲突的处理界面。中间步骤只保留用户确认的决定，关闭窗口时可放弃。
最后一步在写车道中复核所有冲突类别仍与原快照相符，再应用结果并标记整条路径。
树冲突与其它类别共存时提供保留工作状态，避免删除同一路径上已决定保留的内容或属性。

SVN 1.14.5 的 `svn info --xml` 在文本与属性冲突共存时可能重复报告冲突来源，并以传入文本副本代替属性拒绝文件的路径。
相同来源仅显示一次；属性界面仍以 SVN 提供的属性值为准。此时实际的属性拒绝文件可能仍列为未纳管，预览版按 SVN 明确报告的路径过滤。

## 6. 测试要求

- 行比较：把得到的更改应用到左侧必须得到右侧（随机输入，固定种子，至少 2,000 组）；相同输入结果为空；
  各 `Whitespace` 选项的语义；预算退化路径。
- 行内差异：汉字、制表符、超长行、组合字符；偏移以 UTF-16 计并有断言。
- 解码：UTF-8、带 BOM、UTF-16、GB18030、混合行尾符、无末尾换行、二进制判定、往返。
- 三方合并：`merge(base, x, base)` 的更改块全为 `mineOnly` 且结果等于 x；`merge(base, x, x)` 无冲突；
  对称性（交换我的与他们的，冲突块位置不变）；逐个解决后结果正确；夹具 `conflicts` 中的文本冲突得到
  1 个冲突块、1 个来自对方的自动合并、1 个来自我的自动合并。
- 性能预算见 03-Architecture §9。
