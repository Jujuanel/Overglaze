import AppKit
import Observation
import Sparkle

/// Sparkle 2 (docs/release.md). Sparkle checks the appcast once a day while
/// automatic checks are on; every update waits for the user to install it.
///
/// Overglaze has no Dock icon, so Sparkle cannot bring a scheduled alert to
/// the front except right after launch. Any other update a scheduled check
/// finds waits as `pending`, shown in the menu bar panel, until the user
/// opens it.
@Observable
final class Updater: NSObject, SPUStandardUserDriverDelegate {
    @ObservationIgnored private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

    /// False while an update session is under way.
    private(set) var canCheck = false
    /// The version of an update found in the background and not yet seen.
    private(set) var pending: String?

    var automaticallyChecks = false {
        didSet { controller.updater.automaticallyChecksForUpdates = automaticallyChecks }
    }

    var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    func start() {
        controller.startUpdater()
        automaticallyChecks = controller.updater.automaticallyChecksForUpdates
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let canCheck = updater.canCheckForUpdates
            Task { @MainActor [weak self] in self?.canCheck = canCheck }
        }
    }

    /// Also brings back an update session already under way, such as the one
    /// behind `pending`.
    func checkForUpdates() {
        // Sparkle's own activation leaves its window behind other apps when
        // asked from the menu bar panel.
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    // MARK: SPUStandardUserDriverDelegate

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        pending = update.displayVersionString
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pending = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        pending = nil
    }
}
