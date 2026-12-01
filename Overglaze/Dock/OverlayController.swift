import AppKit
import QuartzCore

/// A transparent, click-through window that sits exactly on one Dock icon,
/// just above the Dock's own window level. It lives in the overlay Space and
/// stays ordered in; hiding only changes its opacity, since ordering it in
/// again would put it back on the regular Spaces.
final class OverlayPanel: NSPanel {
    let imageLayer = CALayer()
    private(set) var shown = false
    private(set) var placed = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        alphaValue = 0
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = NSView()
        view.wantsLayer = true
        imageLayer.contentsGravity = .resize
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        view.layer?.addSublayer(imageLayer)
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Windows sit on whole points, while the Dock may draw a body on a half
    /// point; the window covers the body and the image sits inside it.
    func draw(_ image: CGImage, in body: CGRect, space: OverlaySpace?) {
        let frame = body.integral
        if self.frame != frame { setFrame(frame, display: false) }
        imageLayer.frame = body.offsetBy(dx: -frame.minX, dy: -frame.minY)
        imageLayer.contents = image
        guard !placed else { return }
        placed = true
        orderFrontRegardless()
        space?.add(self)
    }

    func move(to body: CGRect) {
        let frame = body.integral
        if self.frame != frame { setFrame(frame, display: false) }
        imageLayer.frame = body.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    /// Disappears at once (the Dock is about to move the icon) and fades back
    /// in, so the hand-off with the Dock's own icon is not a hard cut.
    func setShown(_ shown: Bool) {
        guard shown != self.shown else { return }
        self.shown = shown
        NSAnimationContext.runAnimationGroup { context in
            context.duration = shown ? 0.2 : 0
            animator().alphaValue = shown ? 1 : 0
        }
    }
}

/// Draws the usage overlay on each enabled target app's Dock tile. Renders
/// only when something visible changes; a display link runs only while an
/// icon is animating.
final class OverlayController: NSObject {
    private let settings: AppSettings
    private let store: UsageStore
    private let dock: DockTracker

    private final class Overlay {
        let panel = OverlayPanel()
        var animator = IconAnimator()
        var target: IconTarget?
        var frame: CGRect = .zero
        var artwork: IconArtwork?
        var unitBody: CGRect?
        var icon: NSImage?
        var iconURL: URL?
        var animating = false
        var needsCrispArtwork = false
    }

    private var overlays: [TargetApp: Overlay] = [:]
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var crispTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private let space = OverlaySpace()
    /// A full-screen app's Space is active; the Dock is hidden there.
    private var fullScreen = false

    init(settings: AppSettings, store: UsageStore, dock: DockTracker) {
        self.settings = settings
        self.store = store
        self.dock = dock
    }

    func start() {
        dock.onChange = { [weak self] in self?.sync() }
        dock.onDockScan = { [weak self] in self?.syncSpace() }
        fullScreen = space?.isFullScreenActive ?? false
        syncSpace()
        observeModel()

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                self?.sync()
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fullScreen = self.space?.isFullScreenActive ?? false
                self.sync()
            }
        })
        // An updated app may have a new icon.
        observers.append(workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                               object: nil, queue: .main) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let app = TargetApp.allCases.first(where: { $0.bundleIdentifier == bundleID }),
                      let overlay = self?.overlays[app] else { return }
                overlay.icon = nil
                overlay.unitBody = nil
                overlay.artwork = nil
                self?.sync()
            }
        })
        sync()
    }

    /// Re-syncs whenever a setting, a usage snapshot or the store's clock changes.
    private func observeModel() {
        withObservationTracking {
            settings.touchAll()
            _ = store.snapshot
            _ = store.now
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.sync()
                self?.observeModel()
            }
        }
    }

    // MARK: - Sync

    private func syncSpace() {
        let placed = overlays.values.map(\.panel).filter(\.placed)
        space?.syncDock(pid: dock.dockPID, windows: placed)
    }

    func sync() {
        let hovered = dock.hoveredApp()
        for app in TargetApp.allCases {
            guard settings.enabledApps.contains(app) else {
                // An app turned off keeps no overlay window.
                overlays.removeValue(forKey: app)?.panel.orderOut(nil)
                continue
            }
            // While the Dock bounces or shifts icons, and where the Dock is
            // hidden, the overlay steps aside.
            guard !fullScreen, !dock.shifting, let tile = dock.tiles[app], !tile.bouncing,
                  isOnScreen(tile.frame),
                  let target = IconTarget.make(app: app, store: store, settings: settings,
                                               hovering: hovered == app, reduceMotion: reduceMotion) else {
                if let overlay = overlays[app] {
                    overlay.panel.setShown(false)
                    overlay.animating = false
                }
                continue
            }
            let overlay = overlays[app] ?? Overlay()
            overlays[app] = overlay
            if overlay.iconURL != tile.url {
                overlay.iconURL = tile.url
                overlay.icon = nil
                overlay.unitBody = nil
                overlay.artwork = nil
            }
            let moved = overlay.frame != tile.frame
            let targetChanged = overlay.target != target
            let revealing = !overlay.panel.shown
            overlay.frame = tile.frame
            guard moved || targetChanged || revealing || overlay.needsCrispArtwork else { continue }
            overlay.target = target
            let result = overlay.animator.step(toward: target, dt: 0)
            overlay.animating = result.animating
            if moved && !targetChanged && !revealing && overlay.artwork != nil {
                reposition(overlay)
            } else {
                render(app, overlay, allowArtworkRebuild: revealing || !moved || overlay.artwork == nil)
            }
            overlay.panel.setShown(true)
        }
        if overlays.values.contains(where: \.animating) { startDisplayLink() }
    }

    private func reposition(_ overlay: Overlay) {
        let scale = NSScreen.screens.first { $0.frame.intersects(overlay.frame) }?.backingScaleFactor ?? 2
        let pixels = Int((overlay.frame.width * scale).rounded())
        let side = CGFloat(pixels) / scale
        let frame = CGRect(x: (overlay.frame.minX * scale).rounded() / scale,
                           y: (overlay.frame.minY * scale).rounded() / scale,
                           width: side, height: side)
        overlay.panel.move(to: frame)
        if overlay.artwork?.pixels != pixels {
            overlay.needsCrispArtwork = true
            scheduleCrispRefresh()
        }
    }

    private func scheduleCrispRefresh() {
        crispTimer?.invalidate()
        let timer = Timer(timeInterval: 0.12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.crispTimer = nil
                for (app, overlay) in self.overlays where overlay.needsCrispArtwork && overlay.panel.shown {
                    overlay.needsCrispArtwork = false
                    self.render(app, overlay, allowArtworkRebuild: true)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        crispTimer = timer
    }

    private func render(_ app: TargetApp, _ overlay: Overlay, allowArtworkRebuild: Bool = true) {
        guard let target = overlay.target else { return }
        let scale = NSScreen.screens.first { $0.frame.intersects(overlay.frame) }?.backingScaleFactor ?? 2
        let pixels = Int((overlay.frame.width * scale).rounded())
        if overlay.artwork?.pixels != pixels {
            if allowArtworkRebuild || overlay.artwork == nil {
                if overlay.icon == nil, let url = overlay.iconURL {
                    overlay.icon = NSWorkspace.shared.icon(forFile: url.path)
                    overlay.unitBody = overlay.icon.flatMap { IconArtwork.unitBody(of: $0) }
                }
                overlay.artwork = overlay.icon.flatMap {
                    IconArtwork(icon: $0, pixels: pixels, fillingBody: true, cachedUnitBody: overlay.unitBody)
                }
                overlay.needsCrispArtwork = false
            } else {
                overlay.needsCrispArtwork = true
                scheduleCrispRefresh()
            }
        }
        guard let artwork = overlay.artwork,
              let image = IconRenderer.render(overlay.animator.frame(for: target), artwork: artwork, scale: scale) else { return }
        // The Dock draws the body on whole pixels; so does the overlay, one
        // image pixel per screen pixel.
        let side = CGFloat(pixels) / scale
        let frame = CGRect(x: (overlay.frame.minX * scale).rounded() / scale, y: (overlay.frame.minY * scale).rounded() / scale,
                           width: side, height: side)
        overlay.panel.draw(image, in: frame, space: space)
    }

    private func isOnScreen(_ frame: CGRect) -> Bool {
        NSScreen.screens.contains { $0.frame.intersection(frame).width >= frame.width * 0.9 }
    }

    // MARK: - Animation

    private func startDisplayLink() {
        guard displayLink == nil, let screen = NSScreen.main else { return }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        // The waves take seconds per cycle; 24 fps is smooth for them.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 24, preferred: 24)
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTick = 0
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTick == 0 ? 1.0 / 60 : min(0.1, now - lastTick)
        lastTick = now
        var any = false
        for (app, overlay) in overlays where overlay.animating && overlay.panel.shown {
            guard let target = overlay.target else { continue }
            let result = overlay.animator.step(toward: target, dt: dt)
            overlay.animating = result.animating
            if result.changed { render(app, overlay) }
            any = any || result.animating
        }
        if !any {
            link.invalidate()
            displayLink = nil
        }
    }
}
