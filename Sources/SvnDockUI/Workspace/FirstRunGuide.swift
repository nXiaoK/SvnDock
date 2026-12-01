import SwiftUI

struct FirstRunGuide: View {
    let systemSettings: WorkspaceSystemSettings
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.large) {
            Text("欢迎使用 \(WorkspaceCopy.productName)")
                .font(DesignType.windowTitle)
                .accessibilityAddTraits(.isHeader)
            setting("登录时启动", symbol: "power", description: "登录 Mac 时启动 SvnDock，让角标和右键命令随时可用。") {
                if systemSettings.requestsLogin {
                    Text(systemSettings.login == .requiresApproval ? "请在系统设置的登录项中允许 SvnDock" : "已开启")
                        .foregroundStyle(.secondary)
                } else {
                    Button("开启登录时启动", action: enableLogin)
                        .disabled(!systemSettings.canSetLogin)
                        .accessibilityIdentifier("first-run-login")
                }
                if systemSettings.loginChangeFailed {
                    Text("无法更改登录项。请检查系统设置中的登录项。")
                        .foregroundStyle(.secondary)
                }
            }
            setting("Finder 扩展", symbol: "folder",
                    description: WorkspaceCopy.enableFinderExtension
                        + "\n如果曾启用“SvnDock Preview”的 Finder 扩展，请在系统设置中关闭它。") {
                Button("打开扩展设置", action: openExtensions)
                    .disabled(systemSettings.finder == .missing)
                    .accessibilityIdentifier("first-run-finder")
            }
            HStack {
                Spacer()
                Button(systemSettings.requestsLogin || systemSettings.finder == .enabled ? "完成" : "跳过", action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("first-run-skip")
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.settingsSize.width)
        .accessibilityIdentifier("first-run")
    }

    func enableLogin() { systemSettings.setLoginEnabled(true) }

    func openExtensions() { systemSettings.openFinderSettings() }

    private func setting<Controls: View>(_ title: String, symbol: String, description: String,
                                        @ViewBuilder controls: () -> Controls) -> some View {
        VStack(alignment: .leading, spacing: DesignMetrics.small) {
            Label(title, systemImage: symbol).font(DesignType.paneTitle)
                .accessibilityAddTraits(.isHeader)
            Text(description).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            controls()
        }
    }
}
