import AppKit
import os

/// Places overlay windows in the Dock's own SkyLight Space so they stay with
/// the Dock across Space switches and Mission Control transitions.
///
/// Windows on regular Spaces slide out with the outgoing Space and shrink with
/// Mission Control. A separate app-owned SkyLight Space solves Space switches,
/// but during Mission Control animations the Dock temporarily raises its own
/// Space to absolute level 1, placing the Dock above a level-0 Space. Sharing
/// the Dock's Space keeps the overlays one window level above the Dock at all
/// times without elevating them above menus or system UI outside Mission
/// Control.
///
/// If the Dock's Space cannot be joined, falls back to an app-owned SkyLight
/// Space; if SkyLight calls are missing in a future macOS, overlays stay on
/// regular Spaces.
final class OverlaySpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindowsAndRemoveFromSpaces = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    private typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias GetActiveSpace = @convention(c) (Int32) -> UInt64
    private typealias SpaceGetType = @convention(c) (Int32, UInt64) -> Int32

    private let connection: Int32
    private let createSpace: SpaceCreate
    private let setAbsoluteLevel: SpaceSetAbsoluteLevel
    private let showSpaces: ShowSpaces
    private let addWindows: AddWindowsAndRemoveFromSpaces
    private let copySpacesForWindows: CopySpacesForWindows
    private let activeSpace: GetActiveSpace
    private let spaceType: SpaceGetType

    private var space: UInt64 = 0
    private var fallbackSpace: UInt64 = 0
    private var attachedDockPID: pid_t = 0
    private var usingDockSpace = false
    private var dockSpaceDenied = false
    private static let log = Logger(subsystem: "dev.jujuanel.overglaze", category: "dock")

    /// SkyLight Space types: system/unmanaged Space (3) and full-screen app Space (4).
    private static let systemSpaceType: Int32 = 3
    private static let fullScreenSpaceType: Int32 = 4
    /// Covers both managed user Spaces and unmanaged system Spaces.
    private static let allSpacesMask: Int32 = 0xFFFF

    init?() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW) else {
            Self.log.error("SkyLight is unavailable; overlays stay on the regular Spaces")
            return nil
        }
        func load<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let main = load("SLSMainConnectionID", as: MainConnection.self),
              let create = load("SLSSpaceCreate", as: SpaceCreate.self),
              let setLevel = load("SLSSpaceSetAbsoluteLevel", as: SpaceSetAbsoluteLevel.self),
              let show = load("SLSShowSpaces", as: ShowSpaces.self),
              let add = load("SLSSpaceAddWindowsAndRemoveFromSpaces", as: AddWindowsAndRemoveFromSpaces.self),
              let copySpaces = load("SLSCopySpacesForWindows", as: CopySpacesForWindows.self),
              let active = load("SLSGetActiveSpace", as: GetActiveSpace.self),
              let type = load("SLSSpaceGetType", as: SpaceGetType.self) else {
            Self.log.error("SkyLight space calls are missing; overlays stay on the regular Spaces")
            return nil
        }
        connection = main()
        createSpace = create
        setAbsoluteLevel = setLevel
        showSpaces = show
        addWindows = add
        copySpacesForWindows = copySpaces
        activeSpace = active
        spaceType = type
    }

    /// Keeps overlay windows attached to the Dock's current Space, re-attaching
    /// them if the Dock restarts or recreates its Space.
    func syncDock(pid: pid_t, windows: [NSWindow]) {
        guard pid != 0, !dockSpaceDenied else { return }
        let dockSpaces = findDockSpaces(pid: pid)
        guard let target = dockSpaces.first else { return }
        if usingDockSpace, attachedDockPID == pid, dockSpaces.contains(space) { return }
        if windows.isEmpty {
            space = target
            attachedDockPID = pid
            usingDockSpace = true
            return
        }
        let ids = windows.map(\.windowNumber) as CFArray
        if addWindows(connection, target, ids, Self.allSpacesMask) == 0 {
            space = target
            attachedDockPID = pid
            usingDockSpace = true
            Self.log.notice("attached overlays to Dock space \(target)")
        } else {
            fallBackToOwnSpace(windows: windows)
        }
    }

    /// Moves a window into the overlay Space, out of every other Space.
    /// The window must already be ordered in.
    func add(_ window: NSWindow) {
        if space == 0 {
            space = ensureFallbackSpace()
            usingDockSpace = false
        }
        guard addWindows(connection, space, [window.windowNumber] as CFArray, Self.allSpacesMask) != 0,
              usingDockSpace else { return }
        if let refreshed = findDockSpaces(pid: attachedDockPID).first,
           refreshed != space,
           addWindows(connection, refreshed, [window.windowNumber] as CFArray, Self.allSpacesMask) == 0 {
            space = refreshed
            return
        }
        fallBackToOwnSpace(windows: [window])
    }

    /// The active Space belongs to a full-screen app, where the Dock is hidden.
    var isFullScreenActive: Bool {
        spaceType(connection, activeSpace(connection)) == Self.fullScreenSpaceType
    }

    private func fallBackToOwnSpace(windows: [NSWindow]) {
        dockSpaceDenied = true
        usingDockSpace = false
        attachedDockPID = 0
        space = ensureFallbackSpace()
        Self.log.error("cannot join Dock space; falling back to app-owned SkyLight space \(self.space)")
        guard !windows.isEmpty else { return }
        _ = addWindows(connection, space, windows.map(\.windowNumber) as CFArray, Self.allSpacesMask)
    }

    private func ensureFallbackSpace() -> UInt64 {
        if fallbackSpace != 0 { return fallbackSpace }
        // Flag 1: a plain overlay Space (other values make Finder draw desktop icons in it).
        let created = createSpace(connection, 1, nil)
        _ = setAbsoluteLevel(connection, created, 0)
        _ = showSpaces(connection, [created] as CFArray)
        fallbackSpace = created
        return created
    }

    /// System Spaces hosting a Dock-level window of the Dock process, in
    /// front-to-back order, preferring a window named "Dock" when names are
    /// readable.
    private func findDockSpaces(pid: pid_t) -> [UInt64] {
        guard let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        var named: [UInt64] = []
        var others: [UInt64] = []
        for entry in list {
            guard (entry[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (entry[kCGWindowLayer as String] as? Int) == dockLevel,
                  let wid = entry[kCGWindowNumber as String] as? Int,
                  let raw = copySpacesForWindows(connection, Self.allSpacesMask, [wid] as CFArray)?.takeRetainedValue(),
                  let spaces = raw as? [UInt64] else { continue }
            let isNamedDock = (entry[kCGWindowName as String] as? String) == "Dock"
            for sid in spaces where spaceType(connection, sid) == Self.systemSpaceType {
                if isNamedDock {
                    if !named.contains(sid) { named.append(sid) }
                } else if !others.contains(sid) {
                    others.append(sid)
                }
            }
        }
        return named + others.filter { !named.contains($0) }
    }
}
