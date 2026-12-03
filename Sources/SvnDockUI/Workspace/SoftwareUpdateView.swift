import AppKit
import SwiftUI
import SvnDockFeatures
import UniformTypeIdentifiers

struct SoftwareUpdateView: View {
    static let windowID = "software-update"
    static let checkTitle = "检查应用更新…"

    @Environment(\.dismiss) private var dismiss
    @Environment(\.svndockTheme) private var theme
    @State private var model: SoftwareUpdateModel
    private var automaticallyChecks: Binding<Bool>?
    private var hasRunningOperations: Bool
    private var terminateApp: @MainActor () -> Void
    @State private var checkAttempt = 0
    @State private var pendingDownload: SoftwareUpdate?
    @State private var pendingInstall: SoftwareUpdate?
    @State private var archive: UpdateArchiveDocument?
    @State private var isSaving = false
    @State private var downloadMessage: String?

    init(model: SoftwareUpdateModel = SoftwareUpdateModel(),
         automaticallyChecks: Binding<Bool>? = nil,
         hasRunningOperations: Bool = false,
         terminateApp: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        _model = State(initialValue: model)
        self.automaticallyChecks = automaticallyChecks
        self.hasRunningOperations = hasRunningOperations
        self.terminateApp = terminateApp
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            VStack(alignment: .leading, spacing: DesignMetrics.tight) {
                Text(title).font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
                let version = model.service.currentVersion
                Text("当前版本  \(version.isEmpty ? "未知" : version)").foregroundStyle(.secondary)
            }
            detail
            if let automaticallyChecks {
                Toggle("启动时自动检查更新", isOn: automaticallyChecks)
                    .toggleStyle(.checkbox)
                    .font(DesignType.secondary)
                    .accessibilityIdentifier("update-window-auto-check")
            }
            HStack(spacing: DesignMetrics.small) {
                if let releasePage { Link("发行说明", destination: releasePage) }
                Spacer()
                if case .readyToRestart = model.installPhase {
                    Button("稍后重启") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("立即重启并更新") {
                        model.restartToApply(terminate: terminateApp)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(hasRunningOperations || model.installPhase == .restarting)
                    .accessibilityIdentifier("restart-and-update")
                } else {
                    Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("重新检查") {
                        downloadMessage = nil
                        checkAttempt += 1
                    }
                    .disabled(isBusy)
                    if let update {
                        if model.service.canInstallInPlace {
                            Button("保存 ZIP…") {
                                downloadMessage = nil
                                pendingDownload = update
                            }
                            .disabled(isBusy)
                            Button("一键更新") {
                                downloadMessage = nil
                                pendingInstall = update
                            }
                            .keyboardShortcut(.defaultAction)
                            .disabled(isBusy)
                            .accessibilityIdentifier("install-update-now")
                        } else {
                            Button("下载 ZIP…") {
                                downloadMessage = nil
                                pendingDownload = update
                            }
                            .keyboardShortcut(.defaultAction)
                            .disabled(isBusy)
                        }
                    }
                }
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentMaximum, alignment: .leading)
        .background(theme.isNative ? Color.clear : theme.canvas)
        .accessibilityIdentifier("software-update")
        .task(id: checkAttempt) {
            if checkAttempt > 0 || model.phase == .idle { await model.check() }
        }
        .task(id: pendingDownload) {
            if let pendingDownload { await download(pendingDownload) }
        }
        .task(id: pendingInstall) {
            if let pendingInstall {
                defer { self.pendingInstall = nil }
                await model.install(pendingInstall)
            }
        }
        .fileExporter(isPresented: $isSaving, document: archive, contentType: .zip,
                      defaultFilename: archive.map { ($0.filename as NSString).deletingPathExtension }) { result in
            archive = nil
            switch result {
            case .success:
                downloadMessage = "ZIP 已保存。请退出 SvnDock，解压后替换现有 App。"
            case .failure(let error as CocoaError) where error.code == .userCancelled:
                break
            case .failure:
                downloadMessage = "无法保存 ZIP。请重新下载并选择可写入的位置。"
            }
        }
    }

    private var isBusy: Bool {
        model.phase == .idle || model.phase == .checking || pendingDownload != nil || pendingInstall != nil
            || model.installPhase == .downloading || model.installPhase == .restarting || isSaving
    }

    private var update: SoftwareUpdate? {
        guard case .finished(.available(let update)) = model.phase else { return nil }
        return update
    }

    private var releasePage: URL? {
        if case .finished(.incompatible(_, let page, _)) = model.phase { return page }
        return update?.releasePage
    }

    private var title: String {
        switch model.installPhase {
        case .readyToRestart(let staged):
            return "已准备好更新到 \(staged.update.version)"
        case .restarting:
            return "正在重启并应用更新…"
        default:
            break
        }
        switch model.phase {
        case .idle, .checking: return "正在检查应用更新"
        case .finished(.noRelease): return "暂无正式发行版"
        case .finished(.upToDate): return "已是最新版本"
        case .finished(.available(let release)): return "可更新到 \(release.version)"
        case .finished(.incompatible(let version, _, _)): return "\(version) 暂无法安装"
        case .failed: return "检查更新失败"
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.installPhase {
        case .downloading:
            ProgressView("正在下载、解压并校验新版本…").controlSize(.small)
        case .readyToRestart(let staged):
            if hasRunningOperations {
                explanation("已下载并校验 \(staged.update.version)，但当前有正在执行的 SVN 操作。请等待操作完成后再点击“立即重启并更新”。")
            } else {
                explanation("已下载并校验 \(staged.update.version)。点击“立即重启并更新”将自动替换当前应用并重新打开。")
            }
        case .restarting:
            ProgressView("正在替换应用并重新启动…").controlSize(.small)
        case .failed(let error):
            explanation(installErrorMessage(error))
        case .idle:
            phaseDetail
        }
    }

    @ViewBuilder private var phaseDetail: some View {
        switch model.phase {
        case .idle, .checking:
            ProgressView("正在查询 GitHub Releases…").controlSize(.small)
        case .finished(.available) where pendingDownload != nil:
            ProgressView("正在下载并校验 ZIP…").controlSize(.small)
        case .finished(.available):
            if let downloadMessage {
                explanation(downloadMessage)
            } else if model.service.canInstallInPlace {
                explanation("点击“一键更新”将在应用内自动下载、校验并准备就绪，重启 SvnDock 后立即生效。")
            } else {
                explanation("当前应用所在位置不可自动替换。保存 ZIP 后，请退出 SvnDock，解压并替换现有 App。")
            }
        case .finished(.incompatible(_, _, .architecture)):
            explanation("该发行版没有与当前 App 架构匹配的安装包。")
        case .finished(.incompatible(_, _, .macOS(let minimum))):
            explanation("该发行版需要 macOS \(minimum) 或更高版本。")
        case .failed(.rateLimited):
            explanation("GitHub 请求次数暂时达到上限，请稍后重试。")
        case .failed(.invalidRelease), .failed(.verificationFailed):
            explanation("GitHub 上的更新包信息不完整或校验失败，请稍后重新检查。")
        case .failed(.unavailable), .failed(.installUnsupported), .failed(.extractionFailed), .failed(.installFailed):
            explanation("无法取得 GitHub 的发行信息，请检查网络后重试。")
        case .finished(.noRelease), .finished(.upToDate):
            EmptyView()
        }
    }

    private func installErrorMessage(_ error: SoftwareUpdateError) -> String {
        switch error {
        case .verificationFailed: "安装包或签名校验失败，已取消替换。请稍后重试或手动下载 ZIP。"
        case .extractionFailed: "解压更新包失败，请重试或改用“保存 ZIP…”。"
        case .installUnsupported: "当前应用所在位置不可自动替换，请改用“保存 ZIP…”手动替换。"
        case .rateLimited: "GitHub 请求次数暂时达到上限，请稍后重试。"
        case .installFailed: "无法启动自动更新替换程序，请改用“保存 ZIP…”手动替换。"
        case .unavailable, .invalidRelease: "下载更新失败，请检查网络后重试。"
        }
    }

    private func explanation(_ value: String) -> some View {
        Text(value).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func download(_ update: SoftwareUpdate) async {
        defer { pendingDownload = nil }
        do {
            let data = try await model.service.download(update)
            try Task.checkCancellation()
            archive = UpdateArchiveDocument(data: data, filename: update.archiveName)
            isSaving = true
        } catch SoftwareUpdateError.verificationFailed {
            downloadMessage = "ZIP 校验失败。请重新检查更新后再下载。"
        } catch SoftwareUpdateError.rateLimited {
            downloadMessage = "GitHub 请求次数暂时达到上限，请稍后重新下载。"
        } catch {
            if !Task.isCancelled { downloadMessage = "下载失败，请检查网络后重试。" }
        }
    }
}

private struct UpdateArchiveDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.zip]

    let data: Data
    let filename: String

    init(data: Data, filename: String) {
        self.data = data
        self.filename = filename
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.init(data: data, filename: configuration.file.preferredFilename ?? "SvnDock.zip")
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
