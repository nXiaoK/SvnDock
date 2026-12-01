import AppKit
import SvnDockFeatures

@MainActor
public final class SvnDockLifecycle: NSObject, NSApplicationDelegate {
    let model: AppModel
    private var startup: Task<Void, Never>?
    private var routing: Task<Void, Never>?
    private var showMainWindow: (@MainActor () -> Void)?
    private var pendingMainWindow = false

    public override init() {
        model = AppModel.standard()
        super.init()
    }

    init(model: AppModel, showMainWindow: @escaping @MainActor () -> Void) {
        self.model = model
        self.showMainWindow = showMainWindow
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) { start() }

    public func applicationDidBecomeActive(_ notification: Notification) { model.applicationDidActivate() }

    public func application(_ application: NSApplication, open urls: [URL]) { receiveFinderURLs(urls) }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await model.flushDrafts()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @discardableResult
    func start() -> Task<Void, Never> {
        if let startup { return startup }
        let task = Task { [weak self, model] in
            await model.start()
            await model.consumePendingFinderCommands()
            if model.loadState != .ready { self?.startup = nil }
        }
        startup = task
        return task
    }

    @discardableResult
    func receiveFinderURLs(_ urls: [URL]) -> Task<Void, Never>? {
        let routed = urls.filter(model.recognizesFinderURL)
        guard !routed.isEmpty else { return nil }
        openMainWindow()
        let startup = start()
        let previous = routing
        let task = Task { [model] in
            await startup.value
            await previous?.value
            await model.receiveFinderURLs(routed)
        }
        routing = task
        return task
    }

    func bindMainWindow(_ show: @escaping @MainActor () -> Void) {
        showMainWindow = show
        if pendingMainWindow {
            pendingMainWindow = false
            show()
        }
    }

    func openMainWindow() {
        if let showMainWindow { showMainWindow() }
        else { pendingMainWindow = true }
    }
}
