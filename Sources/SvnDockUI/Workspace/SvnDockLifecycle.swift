import AppKit
import SvnDockFeatures

@MainActor
protocol WorkspaceActivation {
    func setDockVisible(_ visible: Bool)
    func activate()
    func terminate()
}

@MainActor
private struct AppKitWorkspaceActivation: WorkspaceActivation {
    func setDockVisible(_ visible: Bool) {
        let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
    func activate() { NSApp.activate() }
    func terminate() { NSApp.terminate(nil) }
}

@MainActor
public final class SvnDockLifecycle: NSObject, NSApplicationDelegate {
    let model: AppModel
    let systemSettings: WorkspaceSystemSettings
    private let activation: (any WorkspaceActivation)?
    private var startup: Task<Void, Never>?
    private var routing: Task<Void, Never>?
    private var showMainWindow: (@MainActor () -> Void)?
    private var pendingMainWindow = false

    public override init() {
        model = AppModel.standard()
        activation = AppKitWorkspaceActivation()
        systemSettings = WorkspaceSystemSettings(loginItems: SystemLoginItems(), finder: SystemFinderExtension())
        super.init()
    }

    init(model: AppModel, showMainWindow: @escaping @MainActor () -> Void, activation: (any WorkspaceActivation)? = nil,
         systemSettings: WorkspaceSystemSettings = WorkspaceSystemSettings()) {
        self.model = model
        self.showMainWindow = showMainWindow
        self.activation = activation
        self.systemSettings = systemSettings
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) { start() }

    public func applicationDidBecomeActive(_ notification: Notification) {
        systemSettings.refresh()
        model.applicationDidActivate()
    }

    public func application(_ application: NSApplication, open urls: [URL]) { receiveFinderURLs(urls) }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { lastWindowDidClose() }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            await model.flushDrafts()
            // Bound snapshot deletion on quit so large working-copy clones cannot stall termination or soft-update restarts;
            // any remaining files are cleaned on next launch by purgeEarlierSessions().
            var replied = false
            let reply = {
                guard !replied else { return }
                replied = true
                sender.reply(toApplicationShouldTerminate: true)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1500))
                reply()
            }
            Task { @MainActor [model] in
                await model.discardSessionSnapshots()
                reply()
            }
        }
        return .terminateLater
    }

    @discardableResult
    func start() -> Task<Void, Never> {
        if let startup { return startup }
        let task = Task { [weak self, model, systemSettings] in
            systemSettings.refresh()
            await model.start()
            await model.consumePendingFinderCommands()
            if model.loadState != .ready { self?.startup = nil }
            // Commands that wait for startup do not wait for the repositories to answer.
            Task { await model.checkServersAfterLaunch() }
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

    func lastWindowDidClose() -> Bool {
        guard model.workspacePreferences.runsInBackground else { return true }
        activation?.setDockVisible(false)
        return false
    }

    func openMainWindow(_ copyID: UUID? = nil) {
        if let copyID { model.select(copyID) }
        activation?.setDockVisible(true)
        if let showMainWindow { showMainWindow() }
        else { pendingMainWindow = true }
        activation?.activate()
    }

    func quit() { activation?.terminate() }
}
