import SwiftUI
import SvnDockFeatures
import UniformTypeIdentifiers

struct SoftwareUpdateView: View {
    static let windowID = "software-update"
    static let checkTitle = "检查应用更新…"

    @Environment(\.dismiss) private var dismiss
    @State private var model: SoftwareUpdateModel
    @State private var checkAttempt = 0
    @State private var pendingDownload: SoftwareUpdate?
    @State private var archive: UpdateArchiveDocument?
    @State private var isSaving = false
    @State private var downloadMessage: String?

    init(model: SoftwareUpdateModel = SoftwareUpdateModel()) { _model = State(initialValue: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.medium) {
            VStack(alignment: .leading, spacing: DesignMetrics.tight) {
                Text(title).font(DesignType.windowTitle).accessibilityAddTraits(.isHeader)
                let version = model.service.currentVersion
                Text("当前版本  \(version.isEmpty ? "未知" : version)").foregroundStyle(.secondary)
            }
            detail
            HStack(spacing: DesignMetrics.small) {
                if let releasePage { Link("发行说明", destination: releasePage) }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("重新检查") {
                    downloadMessage = nil
                    checkAttempt += 1
                }
                .disabled(isBusy)
                if let update {
                    Button("下载 ZIP…") {
                        downloadMessage = nil
                        pendingDownload = update
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy)
                }
            }
        }
        .font(DesignType.body)
        .padding(DesignMetrics.large)
        .frame(width: DesignMetrics.contentMaximum, alignment: .leading)
        .accessibilityIdentifier("software-update")
        .task(id: checkAttempt) {
            if checkAttempt > 0 || model.phase == .idle { await model.check() }
        }
        .task(id: pendingDownload) {
            if let pendingDownload { await download(pendingDownload) }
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
        model.phase == .idle || model.phase == .checking || pendingDownload != nil || isSaving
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
        switch model.phase {
        case .idle, .checking: "正在检查应用更新"
        case .finished(.noRelease): "暂无正式发行版"
        case .finished(.upToDate): "已是最新版本"
        case .finished(.available(let release)): "可更新到 \(release.version)"
        case .finished(.incompatible(let version, _, _)): "\(version) 暂无法安装"
        case .failed: "检查更新失败"
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.phase {
        case .idle, .checking:
            ProgressView("正在查询 GitHub Releases…").controlSize(.small)
        case .finished(.available) where pendingDownload != nil:
            ProgressView("正在下载并校验 ZIP…").controlSize(.small)
        case .finished(.available):
            explanation(downloadMessage ?? "保存 ZIP 后，请退出 SvnDock，解压并替换现有 App。")
        case .finished(.incompatible(_, _, .architecture)):
            explanation("该发行版没有与当前 App 架构匹配的安装包。")
        case .finished(.incompatible(_, _, .macOS(let minimum))):
            explanation("该发行版需要 macOS \(minimum) 或更高版本。")
        case .failed(.rateLimited):
            explanation("GitHub 请求次数暂时达到上限，请稍后重试。")
        case .failed(.invalidRelease), .failed(.verificationFailed):
            explanation("GitHub 上的更新包信息不完整或校验失败，请稍后重新检查。")
        case .failed(.unavailable):
            explanation("无法取得 GitHub 的发行信息，请检查网络后重试。")
        case .finished(.noRelease), .finished(.upToDate):
            EmptyView()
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
