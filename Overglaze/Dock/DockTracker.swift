import AppKit
import ApplicationServices
import Observation
import QuartzCore
import os

/// Finds the tiles of the target apps turned on in settings through
/// Accessibility.
///
/// A full scan (every Dock item, its URL and frame) runs after apps launch
/// or quit, on screen changes, and every ten seconds as a safety net. While
/// a target app runs in the background, its tile is checked about seven
/// times a second to catch a bounce as it starts. While something moves
/// (pointer over the Dock, an app launching or quitting, a bounce), the
/// tracked tiles and the Dock's list are polled every frame.
@Observable
final class DockTracker: NSObject {
    struct Tile: Equatable {
        var app: TargetApp
        var url: URL
        /// The icon body the Dock draws, in Cocoa screen coordinates
        /// (bottom-left origin), at rest.
        var frame: CGRect
        /// The Dock is bouncing the icon (launching, or asking for attention).
        /// The tile only counts as settled after resting for a while, since a
        /// bounce touches down between hops.
        var bouncing = false
    }

    private(set) var tiles: [TargetApp: Tile] = [:]
    private(set) var trusted = AXIsProcessTrusted()
    /// True while the Dock is relocating or resizing icons (e.g. an app icon is
    /// being added or removed), so overlays step aside instead of trailing.
    private(set) var shifting = false
    /// Called whenever tile frames or shifting state change.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Called after a full Dock scan completes (startup, Dock restart, display
    /// change, and periodic safety-net scans).
    @ObservationIgnored var onDockScan: (() -> Void)?
    /// Process ID of the running Dock, or 0 if unavailable.
    @ObservationIgnored private(set) var dockPID: pid_t = 0

    /// Apps turned on in settings; the others' tiles are not followed.
    @ObservationIgnored private var trackedApps: Set<TargetApp> = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var elements: [TargetApp: AXUIElement] = [:]
    @ObservationIgnored private var list: AXUIElement?
    @ObservationIgnored private var restingSince: [TargetApp: Date] = [:]
    /// Last AX frame of each tracked item, to notice movement cheaply.
    @ObservationIgnored private var itemRects: [TargetApp: CGRect] = [:]
    @ObservationIgnored private var bundleIDs: [URL: String] = [:]
    /// Target apps that are running; only they can bounce.
    @ObservationIgnored private var runningTargets: Set<TargetApp> = []
    @ObservationIgnored private var watchTimer: Timer?
    /// How long an icon has to stay put before a bounce counts as over.
    /// An attention bounce rests about a second between rounds; this is
    /// longer, so the overlay does not flash back in between.
    private static let settleTime: TimeInterval = 1.5
    /// How long tiles must stay still before a Dock layout shift counts as over.
    private static let shiftSettleTime: TimeInterval = 0.10
    /// Maximum time to stay hidden after a preemptive shift signal if the Dock
    /// does not end up moving.
    private static let preemptiveShiftTimeout: TimeInterval = 0.45
    /// Target apps still launching: the Dock bounces them without the AX
    /// frame showing it.
    @ObservationIgnored private var launching: Set<TargetApp> = []
    @ObservationIgnored private var workspaceObserver: NSKeyValueObservation?
    @ObservationIgnored private var launchObservers: [TargetApp: NSKeyValueObservation] = [:]
    /// All Dock items, expanded, for deciding when to poll quickly.
    @ObservationIgnored private var dockRegion: CGRect = .null
    @ObservationIgnored private var scanTimer: Timer?
    @ObservationIgnored private var fastLink: CADisplayLink?
    @ObservationIgnored private var fastUntil = Date.distantPast
    @ObservationIgnored private var lastListRect: CGRect = .null
    @ObservationIgnored private var shiftStartedAt = Date.distantPast
    @ObservationIgnored private var shiftLastMovedAt = Date.distantPast
    @ObservationIgnored private var shiftSawMotion = false
    @ObservationIgnored private var lastEmptyRescan = Date.distantPast
    @ObservationIgnored private var dockBundleIDs: Set<String> = []
    @ObservationIgnored private var persistentBundleIDs: Set<String> = ["com.apple.finder"]
    @ObservationIgnored private var magnification = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var mouseMonitors: [Any] = []
    @ObservationIgnored private var orientation = "bottom"
    @ObservationIgnored private var lastHovered: TargetApp?
    @ObservationIgnored private var lastScanWasEmpty = false
    private static let log = Logger(subsystem: "dev.jujuanel.overglaze", category: "dock")

    func start() {
        started = true
        scan()
        // A safety net: launches, quits, screen changes and the pointer over
        // the Dock already trigger scans or frame updates.
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        scanTimer = timer

        let watch = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchForBounce() }
        }
        watch.tolerance = 0.02
        RunLoop.main.add(watch, forMode: .common)
        watchTimer = watch

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willLaunchApplicationNotification,
                                               object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self else { return }
                if let id = app?.bundleIdentifier, app?.activationPolicy == .regular, !self.dockBundleIDs.contains(id) {
                    self.beginShift(preemptive: true)
                }
                self.scan()
                self.pollQuickly(for: 1.5)
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scan()
                self?.pollQuickly(for: 1.5)
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                               object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self else { return }
                if let id = app?.bundleIdentifier, self.dockBundleIDs.contains(id), !self.persistentBundleIDs.contains(id) {
                    self.beginShift(preemptive: true)
                }
                self.scan()
                self.pollQuickly(for: 1.5)
            }
        })
        workspaceObserver = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, change in
            let apps = change.newValue ?? []
            Task { @MainActor [weak self] in self?.watchLaunches(apps) }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        })
        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) {
            mouseMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { event in
            handler(event); return event
        }) {
            mouseMonitors.append(local)
        }
    }

    /// Follows only these apps' tiles. With none, the Dock is not polled.
    func track(_ apps: Set<TargetApp>) {
        guard apps != trackedApps else { return }
        trackedApps = apps
        if started { scan() }
    }

    /// Asks macOS to show the Accessibility prompt, then keeps checking.
    func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(options)
    }

    /// The target app under the pointer, if any.
    func hoveredApp(at point: CGPoint = NSEvent.mouseLocation) -> TargetApp? {
        tiles.values.first { $0.frame.contains(point) }?.app
    }

    private func watchLaunches(_ apps: [NSRunningApplication]) {
        if let dock = apps.first(where: { $0.bundleIdentifier == "com.apple.dock" }),
           dock.processIdentifier != dockPID {
            scan()
            // The Dock creates its window and AX tree shortly after spawning.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(0.5))
                self?.scan()
                try? await Task.sleep(for: .seconds(1.0))
                self?.scan()
            }
        }
        for running in apps where !running.isFinishedLaunching {
            guard let app = trackedApps.first(where: { $0.bundleIdentifier == running.bundleIdentifier }),
                  !launching.contains(app) else { continue }
            launching.insert(app)
            markBouncing()
            launchObservers[app] = running.observe(\.isFinishedLaunching, options: [.initial, .new]) { [weak self] running, _ in
                guard running.isFinishedLaunching else { return }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(Self.settleTime))
                    self?.launching.remove(app)
                    self?.launchObservers[app] = nil
                    self?.markBouncing()
                }
            }
        }
    }

    private func markBouncing() {
        var tiles = self.tiles
        for app in tiles.keys where launching.contains(app) { tiles[app]?.bouncing = true }
        let changed = update(&tiles)
        set(tiles, force: changed)
    }

    /// A bounce or Dock layout shift can start at any moment. Checking the
    /// Dock's list and tracked tiles costs only a few AX calls.
    private func watchForBounce() {
        guard fastLink == nil, !trackedApps.isEmpty else { return }
        if let list, let rect = itemRect(list), rect != lastListRect {
            updateFrames()
            pollQuickly(for: 0.6)
            return
        }
        guard !runningTargets.isEmpty else { return }
        // The active app cannot ask for attention, so it cannot bounce.
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        for (app, element) in elements where runningTargets.contains(app) && app.bundleIdentifier != front {
            if let rect = itemRect(element), rect != itemRects[app] {
                updateFrames()
                pollQuickly(for: 0.4)
                return
            }
        }
    }

    // MARK: - Scanning

    /// Only work near the Dock; elsewhere a mouse move costs one rect test.
    private func mouseMoved() {
        guard !trackedApps.isEmpty else { return }
        let point = NSEvent.mouseLocation
        if dockRegion.contains(point) { pollQuickly(for: 0.6) }
        let hovered = hoveredApp(at: point)
        guard hovered != lastHovered else { return }
        lastHovered = hovered
        onChange?()
    }

    private func beginShift(preemptive: Bool) {
        let now = Date.now
        if !shifting {
            shifting = true
            shiftStartedAt = now
            shiftSawMotion = !preemptive
            shiftLastMovedAt = now
            onChange?()
        } else if !preemptive {
            shiftSawMotion = true
            shiftLastMovedAt = now
        } else {
            shiftStartedAt = now
        }
        pollQuickly(for: 0.6)
    }

    private func pollQuickly(for seconds: TimeInterval) {
        fastUntil = max(fastUntil, Date.now.addingTimeInterval(seconds))
        guard fastLink == nil, let screen = NSScreen.main else { return }
        let link = screen.displayLink(target: self, selector: #selector(fastTick(_:)))
        link.add(to: .main, forMode: .common)
        fastLink = link
    }

    @objc private func fastTick(_ link: CADisplayLink) {
        if elements.isEmpty, Date.now.timeIntervalSince(lastEmptyRescan) >= 0.08 {
            lastEmptyRescan = Date.now
            scan()
        } else {
            updateFrames()
        }
        if shifting || tiles.values.contains(where: \.bouncing) {
            fastUntil = max(fastUntil, Date.now.addingTimeInterval(0.3))
        }
        if Date.now > fastUntil {
            link.invalidate()
            fastLink = nil
        }
    }

    private func scan() {
        trusted = AXIsProcessTrusted()
        guard trusted, !trackedApps.isEmpty,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            set([:]); elements = [:]
            return
        }
        dockPID = dock.processIdentifier
        runningTargets = Set(trackedApps.filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleIdentifier).isEmpty
        })
        let dockPrefs = UserDefaults(suiteName: "com.apple.dock")
        orientation = dockPrefs?.string(forKey: "orientation") ?? "bottom"
        magnification = dockPrefs?.bool(forKey: "magnification") ?? false
        var pinned: Set<String> = ["com.apple.finder"]
        if let persistent = dockPrefs?.array(forKey: "persistent-apps") as? [[String: Any]] {
            for entry in persistent {
                if let data = entry["tile-data"] as? [String: Any],
                   let id = data["bundle-identifier"] as? String {
                    pinned.insert(id)
                }
            }
        }
        persistentBundleIDs = pinned
        let application = AXUIElementCreateApplication(dockPID)
        guard let list = (attribute(application, kAXChildrenAttribute) as? [AXUIElement])?
            .first(where: { attribute($0, kAXRoleAttribute) as? String == kAXListRole }) else {
            set([:]); elements = [:]
            return
        }
        self.list = list
        let items = attribute(list, kAXChildrenAttribute) as? [AXUIElement] ?? []
        var found: [TargetApp: AXUIElement] = [:]
        var urls: [TargetApp: URL] = [:]
        var seenBundleIDs: Set<String> = []
        var region = CGRect.null
        for item in items {
            if let rect = itemRect(item) { region = region.union(rect) }
            guard attribute(item, kAXSubroleAttribute) as? String == "AXApplicationDockItem",
                  let url = attribute(item, kAXURLAttribute) as? URL,
                  let bundleID = bundleIdentifier(at: url) else { continue }
            seenBundleIDs.insert(bundleID)
            guard let app = trackedApps.first(where: { $0.bundleIdentifier == bundleID }) else { continue }
            found[app] = item
            urls[app] = url
        }
        // The Dock briefly reports no items while it rebuilds its layout;
        // keep the overlays through one such scan instead of flickering.
        if found.isEmpty, !tiles.isEmpty, !lastScanWasEmpty {
            lastScanWasEmpty = true
            return
        }
        lastScanWasEmpty = found.isEmpty
        dockBundleIDs = seenBundleIDs
        dockRegion = region.isNull ? .null : region.insetBy(dx: -80, dy: -80)
        elements = found
        var tiles: [TargetApp: Tile] = [:]
        for app in found.keys {
            guard let url = urls[app] else { continue }
            tiles[app] = self.tiles[app] ?? Tile(app: app, url: url, frame: .zero)
            tiles[app]?.url = url
        }
        let changed = update(&tiles)
        onDockScan?()
        set(tiles, force: changed)
    }

    private func updateFrames() {
        var tiles = self.tiles
        let changed = update(&tiles)
        set(tiles, force: changed)
    }

    /// Reads the tracked tiles' frames. A tile off the Dock's resting edge is
    /// bouncing; horizontal or size relocation marks the Dock as shifting until
    /// it settles. Returns true if `shifting` changed.
    private func update(_ tiles: inout [TargetApp: Tile]) -> Bool {
        guard let list, let edge = itemRect(list) else { return false }
        let now = Date.now
        let vertical = orientation == "left" || orientation == "right"
        var anyMoved = false
        var significantShift = false
        if !lastListRect.isNull {
            let listAlong = vertical ? abs(edge.minY - lastListRect.minY) : abs(edge.minX - lastListRect.minX)
            let listSize = max(abs(edge.width - lastListRect.width), abs(edge.height - lastListRect.height))
            if listAlong >= 0.5 || listSize >= 0.5 { anyMoved = true }
            if listAlong >= 1 || listSize >= 1 { significantShift = true }
        }
        lastListRect = edge

        for (app, element) in elements {
            guard let ax = itemRect(element), var tile = tiles[app] else { continue }
            if let prev = itemRects[app] {
                let along = vertical ? abs(ax.minY - prev.minY) : abs(ax.minX - prev.minX)
                let size = max(abs(ax.width - prev.width), abs(ax.height - prev.height))
                if along >= 0.5 || size >= 0.5 { anyMoved = true }
                if along >= 1 || size >= 1 { significantShift = true }
            }
            itemRects[app] = ax
            let rect = itemFrame(ax)
            // A hop lifts the icon by several points within a frame; while the
            // Dock slides in or out, icons stay within a point of its edge.
            let atRest = switch orientation {
            case "left": abs(rect.minX - edge.minX) < 2
            case "right": abs(rect.maxX - edge.maxX) < 2
            default: abs(rect.minY - edge.minY) < 2
            }
            if atRest {
                let since = restingSince[app] ?? now
                restingSince[app] = since
                tile.frame = iconBody(in: rect)
                tile.bouncing = launching.contains(app) || now.timeIntervalSince(since) < Self.settleTime && tile.bouncing
            } else {
                restingSince[app] = nil
                tile.bouncing = true
                pollQuickly(for: 0.3)
            }
            tiles[app] = tile
        }

        let magnifying = magnification && dockRegion.contains(NSEvent.mouseLocation)
        var shiftChanged = false
        if significantShift && !magnifying {
            if !shifting {
                shifting = true
                shiftStartedAt = now
                shiftChanged = true
            }
            shiftSawMotion = true
            shiftLastMovedAt = now
            pollQuickly(for: 0.4)
        } else if shifting {
            if anyMoved {
                shiftSawMotion = true
                shiftLastMovedAt = now
            } else if (shiftSawMotion && now.timeIntervalSince(shiftLastMovedAt) >= Self.shiftSettleTime)
                        || (!shiftSawMotion && now.timeIntervalSince(shiftStartedAt) >= Self.preemptiveShiftTimeout) {
                shifting = false
                shiftChanged = true
            }
        }
        return shiftChanged
    }

    private func set(_ new: [TargetApp: Tile], force: Bool = false) {
        guard new != tiles || force else { return }
        if Set(new.keys) != Set(tiles.keys) {
            Self.log.notice("tiles: \(new.map { "\($0.key.rawValue) \(NSStringFromRect($0.value.frame))" }.sorted().joined(separator: "; "), privacy: .public)")
        }
        tiles = new
        onChange?()
    }

    /// AX frame of a Dock item in Cocoa coordinates.
    private func itemRect(_ element: AXUIElement) -> CGRect? {
        var values: CFArray?
        let names = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &values) == .success,
              let pair = values as? [AnyObject], pair.count == 2,
              CFGetTypeID(pair[0]) == AXValueGetTypeID(), CFGetTypeID(pair[1]) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(pair[0] as! AXValue, .cgPoint, &origin)
        AXValueGetValue(pair[1] as! AXValue, .cgSize, &size)
        // AX uses a top-left origin on the primary display.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: origin.x, y: primaryHeight - origin.y - size.height, width: size.width, height: size.height)
    }

    /// Along the Dock an item is the icon size plus a margin: 2 pt for icons
    /// under 48 pt, 4 pt from 48 pt up (those items are also 16 pt deeper
    /// than wide instead of 12).
    private func margin(of item: CGRect) -> CGFloat {
        let vertical = orientation == "left" || orientation == "right"
        let along = vertical ? item.height : item.width
        let across = vertical ? item.width : item.height
        return across - along >= 14 ? 4 : 2
    }

    /// With the Dock on the right, AX reports items one margin closer to the
    /// screen's centre than the Dock's list and its icons.
    private func itemFrame(_ ax: CGRect) -> CGRect {
        orientation == "right" ? ax.offsetBy(dx: margin(of: ax), dy: 0) : ax
    }

    /// The icon body (the rounded square the Dock draws, without its shadow)
    /// inside an item's AX frame, measured from screenshots at Dock sizes
    /// 24–128 on all three edges; it matches to 0 physical pixels.
    ///
    /// The icon square is the item less its margin and starts on a whole point,
    /// so its centre falls on an integer Retina pixel; the Dock's rendered body
    /// therefore extends `ceil(icon * 0.809)` points across all four edges.
    /// Across the Dock the square sits 2 pt (5 pt with the larger margin) off
    /// the item's screen-edge side.
    private func iconBody(in item: CGRect) -> CGRect {
        let vertical = orientation == "left" || orientation == "right"
        let margin = margin(of: item)
        let lift: CGFloat = margin == 4 ? 5 : 2
        let icon = (vertical ? item.height : item.width) - margin
        let side = (icon * 0.809).rounded(.up)
        let inset = (icon - side) / 2
        // AX rounds the square's top-left corner half up; Cocoa's y runs the
        // other way.
        let start = vertical
            ? (item.maxY - margin / 2 - 0.5).rounded(.up) - inset - side
            : (item.minX + margin / 2 + 0.5).rounded(.down) + inset
        switch orientation {
        case "left":
            return CGRect(x: item.minX + lift + inset, y: start, width: side, height: side)
        case "right":
            return CGRect(x: item.maxX - lift - inset - side, y: start, width: side, height: side)
        default:
            return CGRect(x: start, y: item.minY + lift + inset, width: side, height: side)
        }
    }

    private func bundleIdentifier(at url: URL) -> String? {
        if let known = bundleIDs[url] { return known }
        let id = Bundle(url: url)?.bundleIdentifier
        bundleIDs[url] = id
        return id
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
