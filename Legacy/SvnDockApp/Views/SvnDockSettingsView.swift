import AppKit
import FinderSync
import SwiftUI

struct SvnDockSettingsView: View {
    @ObservedObject var preferences: SvnDockPreferences
    @Bindable var store: SvnDockStore
    @State private var finderExtensionEnabled = false
    @AppStorage("workspace.automaticLocalRefresh") private var automaticLocalRefresh = false
    @AppStorage("externalMerge.bcompPath") private var bcompPath = ""

    var body: some View {
        Form {
            Section("工作副本") {
                Toggle("文件变化后自动刷新本地状态", isOn: $automaticLocalRefresh)
                    .help("默认关闭；合并文件事件后读取本地状态，不检查服务器。")
                Text("开启后监听当前工作副本，合并文件事件后刷新；切回应用时也会更新较旧的本地状态。服务器检查仍需手动触发。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("外部三方合并") {
                LabeledContent("Beyond Compare") {
                    TextField("bcomp 命令行程序的绝对路径（留空使用默认位置）", text: $bcompPath)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Beyond Compare bcomp 路径")
                }
                Text("在冲突审阅中打开 Beyond Compare。合并只编辑临时副本，返回应用后预览并明确应用；随后仍需标记冲突已解决。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Button("使用默认位置") { bcompPath = "" }
                    .help(BeyondCompareTool.defaultPath)
            }
            Section("Finder 请求诊断") { FinderDiagnosticsSection(store: store) }
            Section("启动与菜单栏") {
                Toggle(isOn: Binding(
                    get: { preferences.launchAtLogin },
                    set: { enabled in
                        Task { await preferences.setLaunchAtLogin(enabled) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("登录时启动")
                        Text(loginItemDescription)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(preferences.isUpdatingLoginItem)
                .accessibilityLabel("登录时启动")
                .accessibilityHint(loginItemDescription)
                .accessibilityIdentifier("launchAtLoginToggle")

                if preferences.isUpdatingLoginItem {
                    ProgressView("正在更新登录项…")
                        .controlSize(.small)
                }

                if let error = preferences.loginItemError {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("无法更改自启设置", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Text(error)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button("收起提示") { preferences.dismissLoginItemError() }
                    }
                    .font(.system(size: 11))
                }

                Button(preferences.loginItemStatus == .requiresApproval
                       ? "前往系统设置允许自启…" : "管理系统登录项…") {
                    preferences.openLoginItemsSettings()
                }
                .controlSize(.small)

                Toggle(isOn: Binding(
                    get: { preferences.showsMenuBarIcon },
                    set: { preferences.setShowsMenuBarIcon($0) }
                )) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("显示菜单栏图标")
                        Text("快速查看状态、切换工作副本和执行常用操作。关闭主窗口后仍可使用。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("显示菜单栏图标")
                .accessibilityIdentifier("showsMenuBarIconToggle")
            }

            Section("SVN 与 Finder") {
                LabeledContent("SVN 可执行文件") {
                    Text("自动检测 Homebrew 与系统路径")
                        .foregroundStyle(.secondary)
                }
                finderIntegrationSettings
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .tint(SvnDockTheme.accent)
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { refreshSystemStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshSystemStatus()
        }
    }

    private var finderIntegrationSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Finder 集成") {
                Label(finderExtensionEnabled ? "已启用" : "未启用",
                      systemImage: finderExtensionEnabled ? "checkmark.circle" : "circle.dashed")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("finderExtensionStatus")
            }

            Text(finderExtensionEnabled
                 ? "已允许 SvnDock Finder 在 Finder 中显示 SVN 状态和右键菜单。"
                 : "在系统扩展管理中开启“SvnDock Finder”，即可在 Finder 中查看 SVN 状态和使用右键菜单。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Text("绿色 ✓：未修改 · 绿色 ＋：已添加 · 琥珀色：已修改 · 红色：冲突、删除或缺失 · 灰色：未纳管、已忽略或待刷新")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("保持 SvnDock 运行，即可自动更新 Finder 当前浏览目录的状态。角标位置由 macOS 决定；退出 App 后，旧状态会显示为待刷新。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("使用 Finder 原生角标，不会添加或更改文件标签，也不会影响系统标签分类。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if !store.finderBadgeStatusMessage.isEmpty {
                let finderStatusMessage = store.finderBadgeStatusMessage
                Text(finderStatusMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("finderBadgeRefreshStatus")
                if store.finderIntegrationError != nil {
                    Button("重试 Finder 集成") { Task { await store.retryFinderIntegration() } }
                }
            }

            Button {
                FIFinderSyncController.showExtensionManagementInterface()
            } label: {
                Label("打开 Finder 扩展设置…", systemImage: "arrow.up.forward.app")
            }
            .controlSize(.small)
            .help("打开 macOS 的扩展管理界面，由你开启或关闭 SvnDock Finder。")
            .accessibilityIdentifier("openFinderExtensionSettings")

            DisclosureGroup("已启用，但没有状态角标？") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. 确认目录已加入 SvnDock 的工作副本列表，保持 App 运行，刷新本地状态后重新打开 Finder 中的目录。")
                    Text("2. 升级后若右键菜单正常、角标却不显示，可在扩展设置中关闭再开启“SvnDock Finder”。")
                    Text("3. 若仍不显示，请先等待 Finder 的复制、移动任务完成，再按 ⌥⌘Esc，选择“访达”并点按“重新开启”。Finder 会重新连接扩展。")
                    Text("其他同步扩展也可能管理同一目录的角标。若问题持续，可检查它们的监控范围；SvnDock 不会自动关闭其他扩展。")
                }
                .foregroundStyle(.secondary)
                .padding(.top, 6)
            }
            .font(.system(size: 11))
            .accessibilityIdentifier("finderBadgeTroubleshooting")

            DisclosureGroup("没有看到 SvnDock Finder？") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("请将 SvnDock.app 放入“应用程序”文件夹并启动，再重新打开扩展设置。不同 macOS 版本的入口可能不同，也可在系统设置中搜索“扩展”或“Finder”。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button("打开系统登录项与扩展…") {
                        preferences.openLoginItemsSettings()
                    }
                    .controlSize(.small)
                    .help("打开系统登录项页面；较新 macOS 的扩展管理也位于此处。")
                    .accessibilityIdentifier("openFinderExtensionFallbackSettings")
                }
                .padding(.top, 6)
            }
            .font(.system(size: 11))
        }
    }

    private func refreshSystemStatus() {
        preferences.refreshLoginItemStatus()
        finderExtensionEnabled = FIFinderSyncController.isExtensionEnabled
    }

    private var loginItemDescription: String {
        switch preferences.loginItemStatus {
        case .notRegistered:
            "随当前用户登录自动启动 SvnDock。"
        case .enabled:
            "已开启，下次登录此 Mac 时会自动启动。"
        case .requiresApproval:
            "等待系统允许。请在系统设置的登录项中允许 SvnDock。"
        case .notFound:
            "暂未获取系统登录项状态。可尝试开启，未成功时会显示具体原因。"
        }
    }
}
