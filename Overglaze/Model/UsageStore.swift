import AppKit
import Observation
import os

/// Schedules each provider and keeps the latest reading. The last reading
/// stays on the Dock icon while the app is closed or a later read finds
/// nothing new.
@Observable
final class UsageStore {
    private(set) var status: [TargetApp: ProviderStatus] = [:]
    private(set) var snapshot: [TargetApp: UsageSnapshot] = [:]
    /// The one clock readings are shown against: the Dock icons, the previews,
    /// the menu bar panel and the settings window all read it. It advances
    /// every 30 seconds and with every new reading, so countdowns tick and
    /// windows past their reset empty everywhere at once, whether or not the
    /// app that reports usage is running.
    private(set) var now = Date.now
    /// DeepSeek Harness's balance pools; its status and reading here are the Dock pool's.
    let deepSeek = DeepSeekMonitor()

    private static let clockInterval: TimeInterval = 30
    /// Two reads of one app are at least this far apart; a running app is
    /// read this often.
    private static let readInterval: TimeInterval = 60
    /// Antigravity's local service starts listening a few seconds after the app.
    private static let antigravityStartDelay: TimeInterval = 6

    @ObservationIgnored private var clock: Timer?
    /// Apps turned on in settings; the others are never read.
    @ObservationIgnored private var enabled: Set<TargetApp> = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastRead: [TargetApp: Date] = [:]
    /// The one read scheduled per app; requests that come before it join it.
    @ObservationIgnored private var scheduled: [TargetApp: Timer] = [:]
    @ObservationIgnored private var inFlight: Set<TargetApp> = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var distributedObservers: [NSObjectProtocol] = []

    @ObservationIgnored private var screenLocked = false { didSet { deepSeek.paused = screenLocked || asleep } }
    @ObservationIgnored private var asleep = false { didSet { deepSeek.paused = screenLocked || asleep } }

    private static let log = Logger(subsystem: "dev.jujuanel.overglaze", category: "usage")

    init() {
        // The last readings show right away at launch, before any read.
        for app in TargetApp.allCases where app != .deepSeek {
            if let data = UserDefaults.standard.data(forKey: Self.cacheKey(app)),
               let cached = try? JSONDecoder().decode(UsageSnapshot.self, from: data) {
                snapshot[app] = cached
            }
        }
        deepSeek.connect { [weak self] status, reading in
            guard let self else { return }
            if reading != snapshot[.deepSeek] {
                now = .now
                snapshot[.deepSeek] = reading
            }
            setStatus(status, for: .deepSeek)
        }
    }

    private static func cacheKey(_ app: TargetApp) -> String { "lastSnapshot.\(app.rawValue)" }

    /// Schedules docs/usage-sources.md「二、通用实现」.
    func start() {
        let clock = Timer(timeInterval: Self.clockInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.now = .now }
        }
        clock.tolerance = 5
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock

        started = true
        for app in enabled { activate(app, atLaunch: true) }

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.asleep = true }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.asleep = false
                self?.resume(after: 2)
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, let app = TargetApp.allCases.first(where: { $0.bundleIdentifier == bundleID }),
                      self.enabled.contains(app), app.updatesWhileRunning else { return }
                self.showRunState(app)
                self.request(app)
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, let app = TargetApp.allCases.first(where: { $0.bundleIdentifier == bundleID }),
                      self.enabled.contains(app), app.updatesWhileRunning, Self.runningApp(app) == nil else { return }
                self.showRunState(app)
                switch app {
                case .claude:
                    // The cache gets one last read, on the schedule.
                    self.request(.claude)
                case .antigravity:
                    self.scheduled.removeValue(forKey: .antigravity)?.invalidate()
                case .deepSeek:
                    break
                }
            }
        })

        let distributed = DistributedNotificationCenter.default()
        distributedObservers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenLocked = true }
        })
        distributedObservers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screenLocked = false
                self?.resume(after: 1)
            }
        })
    }

    /// Turns apps on and off. An app turned off is not read at all; one
    /// turned on is read right away.
    func track(_ apps: Set<TargetApp>) {
        let added = apps.subtracting(enabled)
        for app in enabled.subtracting(apps) { deactivate(app) }
        enabled = apps
        guard started else { return }
        for app in added { activate(app, atLaunch: false) }
    }

    private func activate(_ app: TargetApp, atLaunch: Bool) {
        guard app != .deepSeek else { return deepSeek.start(atLaunch: atLaunch) }
        showRunState(app)
        request(app)
    }

    private func deactivate(_ app: TargetApp) {
        if app == .deepSeek { deepSeek.stop() }
        scheduled.removeValue(forKey: app)?.invalidate()
    }

    private static func runningApp(_ app: TargetApp) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleIdentifier).first
    }

    /// The prompt to open an app follows whether it runs, at once, on every
    /// path that changes that; readings keep to the schedule.
    private func showRunState(_ app: TargetApp) {
        if Self.runningApp(app) == nil {
            setStatus(.needsAction(.openApp), for: app)
        } else if case .needsAction(.openApp) = status[app] {
            setStatus(snapshot[app].map(ProviderStatus.ready) ?? .loading, for: app)
        }
    }

    // MARK: - Scheduling

    /// Every enabled app read from this Mac, e.g. when the menu bar panel or
    /// the settings window opens. Official APIs keep their own schedule.
    func requestAll(after delay: TimeInterval = 0) {
        let apps = enabled.filter { $0.source != .officialAPI }
        Self.log.debug("read requested for \(apps.count) apps")
        for app in apps { request(app, after: delay) }
    }

    /// After unlocking or waking: every local source, and the queries that
    /// came due meanwhile.
    private func resume(after delay: TimeInterval) {
        for app in enabled where app.source != .officialAPI { request(app, after: delay) }
        if enabled.contains(.deepSeek) { deepSeek.resume(after: delay) }
    }

    /// Asks for a read of `app` no sooner than `delay` from now and no
    /// sooner than `earliestRead` allows. A request joins the read already
    /// scheduled for the app when that one comes first.
    func request(_ app: TargetApp, after delay: TimeInterval = 0) {
        schedule(app, after: delay, tolerance: 1)
    }

    /// No read comes sooner than the minimum interval after the last one,
    /// nor, for Antigravity, before its service has had time to start
    /// listening: asking earlier fails and still spends a read.
    private func earliestRead(_ app: TargetApp) -> Date {
        var earliest = (lastRead[app] ?? .distantPast).addingTimeInterval(Self.readInterval)
        if app == .antigravity, let launched = Self.runningApp(app)?.launchDate {
            earliest = max(earliest, launched.addingTimeInterval(Self.antigravityStartDelay))
        }
        return earliest
    }

    private func schedule(_ app: TargetApp, after delay: TimeInterval, tolerance: TimeInterval) {
        guard started, enabled.contains(app) else { return }
        let due = max(Date.now.addingTimeInterval(delay), earliestRead(app))
        if let pending = scheduled[app], pending.fireDate <= due { return }
        scheduled[app]?.invalidate()
        // A timer's tolerance only ever delays it, so reads never come closer
        // than the minimum interval.
        let timer = Timer(fire: due, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire(app) }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        scheduled[app] = timer
    }

    /// Nothing is read while the screen is locked or the Mac sleeps; unlocking
    /// and waking ask again. A read scheduled too early waits until
    /// `earliestRead` allows it.
    private func fire(_ app: TargetApp) {
        scheduled[app] = nil
        guard enabled.contains(app), !screenLocked, !asleep else { return }
        let earliest = earliestRead(app)
        guard earliest <= .now else {
            schedule(app, after: earliest.timeIntervalSinceNow, tolerance: 1)
            return
        }
        Task { await read(app) }
    }

    /// Claude's cache is read whether or not Claude Desktop runs; Antigravity's
    /// service is asked only while the app runs. A running app is read again
    /// after `readInterval`.
    private func read(_ app: TargetApp) async {
        guard !inFlight.contains(app) else { return }
        inFlight.insert(app)
        defer { inFlight.remove(app) }
        if status[app] == nil || status[app] == .idle { status[app] = .loading }

        switch app {
        case .claude:
            lastRead[app] = .now
            Self.log.debug("claude: reading the cache")
            apply(await ClaudeProvider().fetch())
        case .antigravity:
            guard let running = Self.runningApp(.antigravity) else {
                setStatus(.needsAction(.openApp), for: .antigravity)
                return
            }
            lastRead[app] = .now
            Self.log.debug("antigravity: asking the local service")
            let result = await AntigravityProvider().fetch(app: running.processIdentifier)
            if let value = result.snapshot { adopt(value, for: .antigravity) }
            setStatus(result, for: .antigravity)
        case .deepSeek:
            return // DeepSeekMonitor queries it.
        }
        if Self.runningApp(app) != nil {
            schedule(app, after: Self.readInterval, tolerance: 10)
        }
    }

    private func setStatus(_ next: ProviderStatus, for app: TargetApp) {
        guard status[app] != next else { return }
        status[app] = next
        Self.log.notice("\(app.rawValue, privacy: .public): \(next.logDescription, privacy: .public)")
    }

    // MARK: - Claude

    /// Takes a cache reading unless it is older than the one shown. The
    /// cache only changes while Claude Desktop runs, so when it is closed the
    /// last reading stays with a prompt to open it.
    private func apply(_ result: ClaudeDesktopCache.Result) {
        let next: ProviderStatus
        switch result {
        case .reading(let reading):
            adopt(reading, for: .claude)
            next = Self.runningApp(.claude) != nil ? .ready(snapshot[.claude] ?? reading) : .needsAction(.openApp)
        case .none:
            next = .needsAction(.openApp)
        case .unreadable:
            next = .failed("Claude 桌面端保存用量的方式可能变了，需要更新 Overglaze 才能读取。")
        }
        setStatus(next, for: .claude)
    }

    // MARK: - Readings

    /// docs/usage-sources.md「读数」: a reading of the account shown replaces
    /// it unless older; another account's reading replaces it outright.
    private func adopt(_ reading: UsageSnapshot, for app: TargetApp) {
        if let shown = snapshot[app], shown.account == reading.account, reading.fetchedAt < shown.fetchedAt { return }
        guard reading != snapshot[app] else { return }
        store(reading, for: app)
    }

    /// Shows a reading and saves it for the next launch.
    private func store(_ reading: UsageSnapshot, for app: TargetApp) {
        now = .now
        snapshot[app] = reading
        UserDefaults.standard.set(try? JSONEncoder().encode(reading), forKey: Self.cacheKey(app))
    }

    /// The pool an icon shows: the selected one, or the first one the
    /// account has when the selection does not exist for it.
    func pool(for app: TargetApp, settings: AppSettings) -> UsagePool? {
        let pools = pools(for: app)
        return pools.first { $0.id == settings.poolID(for: app) } ?? pools.first
    }

    /// The last reading, with windows whose reset time has passed emptied.
    func pools(for app: TargetApp) -> [UsagePool] {
        snapshot[app]?.pools.map { $0.current(at: now) } ?? []
    }

    func balance(for app: TargetApp) -> Balance? { snapshot[app]?.balance }
}
