# 搜索输入的视图更新实测

本记录补充 UIP-01、ARCH-01 的直接计数证据。它不是 Instruments 的
SwiftUI 事件统计，也不代表完整应用的 CPU、内存或响应时间基准。

## 测量条件

- 基线：`d3b29b5974f50876ae1ff1baad88bf64a8128d65`。
- 重构后：`3eea0560d67cf1d107becfee82548fdc65e6a3c8`，包含独立的
  `StatusListStore` 和原生 `NSOutlineView` 状态列表。
- 环境：arm64、macOS 26.6.2、Xcode 27.1，Debug 构建。
- 从两个提交分别导出临时源码副本，替换 App 入口为独立 Mock harness；
  不向真实工作副本、登记存储或 Finder 队列注入测试数据。
- `MockSvnDockService` 提供一个虚构工作副本和 2,500 个 `.modified`
  普通文件，路径为 `file-0000.txt` 至 `file-2499.txt`。
- SwiftUI `WindowGroup` 中的 `StatusListView` 内容尺寸固定为 800 × 800 pt。
  初始加载后等待 3 秒，再开始计数。
- 每 250 ms 依次输入 `f`、`fi`、`fil`、`file`、`file-`、`file`、`fil`、
  `fi`、`f`、空串，重复两轮，共 20 次。全部查询均匹配所有文件；结束后再等待 1 秒。
- 仅在临时源码中对 `StatusListView.body`、旧版
  `StatusTreeEntryRowView.body`、新版 `StatusOutlineView.updateNSView`
  和 outline delegate 的 cell 请求入口增加 MainActor 计数。交付的应用不包含计数器。

## 结果

| 计数项 | 基线 | 重构后 |
| --- | ---: | ---: |
| `StatusListView.body` | 38 | 38 |
| SwiftUI 文件行 `body` | 646 | 无 SwiftUI 文件行 |
| 原生 outline `updateNSView` | 不适用 | 38 |
| 原生 outline 的新增 cell 请求 | 不适用 | 0 |
| Store 中可显示的文件数 | 500 | 2,500 |

这组输入仍会更新筛选控件和列表容器。由于过滤后的条目数组没有改变，
新版保留树快照并复用已经可见的原生 cell，没有重新请求文件行。
旧版同一 Store 的发布会触发可见 SwiftUI 文件行的 `body`。

## 限制

- Xcode 的 `xctrace list templates` 确实列出 `SwiftUI`。使用唯一可执行文件名、
  独立 bundle identifier、完整临时 App 包及原生 SwiftUI App 生命周期的录制
  仍报告 `Trace file had no SwiftUI data`，因此未取得报告要求的
  Instruments SwiftUI 前后事件数字。
- 文件行数量受窗口可见区域、系统控件布局和 SwiftUI 调度影响。另一次使用
  `NSHostingView` 的相同输入得到旧行 `body` 722 次、新版 cell 请求 0 次；
  上表只比较同一 SwiftUI `WindowGroup` 布局下的记录。
- 本例刻意使用匹配集合不变的搜索。匹配集合改变、滚动、展开目录、选择、
  服务器状态和操作进度需要各自独立测量；不能从本例推断这些入口的耗时。
- 仍需在可产生 SwiftUI tracing 数据的环境中完成 Instruments 验收。
