import AppKit
import Observation
import ServiceManagement

enum SettingsPage: Hashable {
    case apps
    case appearance
    case general
}

/// Owns the long-lived parts of Overglaze and starts them once.
@Observable
final class AppModel {
    let settings = AppSettings()
    let store = UsageStore()
    let dock = DockTracker()
    let updater = Updater()
    @ObservationIgnored private(set) lazy var overlays = OverlayController(settings: settings, store: store, dock: dock)

    /// The settings page to show; the menu bar sets it before opening the window.
    var settingsPage: SettingsPage? = .apps

    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @ObservationIgnored private var started = false

    func start() {
        guard !started else { return }
        started = true
        trackEnabledApps()
        trackBalancePool()
        store.start()
        dock.start()
        overlays.start()
        updater.start()
    }

    /// An app turned off in settings is neither tracked in the Dock nor read.
    private func trackEnabledApps() {
        let enabled = withObservationTracking { settings.enabledApps } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.trackEnabledApps() }
        }
        dock.track(enabled)
        store.track(enabled)
    }

    /// The DeepSeek Harness pool picked in settings; none switches automatically.
    private func trackBalancePool() {
        let selection = withObservationTracking { settings.poolSelection[.deepSeek] } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.trackBalancePool() }
        }
        store.deepSeek.selection = selection
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSAlert(error: error).runModal()
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Where the app is installed, for its icon and for opening it.
    func url(of app: TargetApp) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier)
    }

    func icon(of app: TargetApp) -> NSImage? {
        url(of: app).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// Its launch makes the store read it.
    func open(_ app: TargetApp) {
        guard let url = url(of: app) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
