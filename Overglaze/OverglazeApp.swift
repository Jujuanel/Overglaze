import ApplicationServices
import SwiftUI

@main
struct OverglazeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel(model: delegate.model)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)

        Window("Overglaze", id: "settings") {
            SettingsView(model: delegate.model)
        }
        .windowResizability(.contentMinSize)
        .defaultPosition(.center)
        .commands {
            // The app menu shows only while the settings window is open.
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { delegate.model.updater.checkForUpdates() }
                    .disabled(!delegate.model.updater.canCheck)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }
}

/// The menu bar glyph. On first launch without Accessibility it opens the
/// settings window, since nothing can show in the Dock until that is granted.
private struct MenuBarLabel: View {
    var model: AppModel
    @Environment(\.openWindow) private var openWindow

    /// The glyph's artboard is 36 pt; menu bar icons are 18 pt.
    private static let glyph: NSImage = {
        let image = NSImage(resource: .menuBarGlyph).copy() as! NSImage
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    var body: some View {
        Image(nsImage: Self.glyph)
            .task {
                guard !AXIsProcessTrusted() else { return }
                model.settingsPage = .general
                openWindow(id: "settings")
                NSApp.activate()
            }
    }
}
