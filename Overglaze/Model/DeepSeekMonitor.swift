import Foundation
import Observation
import os

/// DeepSeek Harness balances (docs/usage-sources.md「四、DeepSeek Harness」):
/// one pool per DeepSeek credential DSH holds, each queried on its own
/// schedule, and the pool the Dock shows.
@Observable
final class DeepSeekMonitor {
    struct Pool: Identifiable, Equatable {
        enum Problem: Equatable {
            /// DSH holds no credential for the pool, or DeepSeek refused it.
            case signIn
            case failed(String)
        }

        var id: String
        var name: String
        var reading: BalanceReading?
        var problem: Problem?
    }

    /// The pools to list: each one DSH holds a credential for, and the one
    /// the Dock shows even without one. The signed-in account comes first.
    private(set) var pools: [Pool] = []
    /// The pool automatic switching picks: the one DSH spent or chose last.
    private(set) var autoPoolID: String?
    /// The pool the user picked; nil switches automatically.
    var selection: String? {
        didSet { if selection != oldValue { refresh() } }
    }
    var dockPoolID: String? {
        selection.map { folded.contains($0) ? DeepSeekProvider.signInPoolID : $0 } ?? autoPoolID
    }

    /// Queries wait while this is set: the screen is locked or the Mac sleeps.
    @ObservationIgnored var paused = false

    /// docs/usage-sources.md「4.4 调度」.
    private static let interval: TimeInterval = 3 * 60
    private static let period: TimeInterval = 60 * 60
    private static let turnQuietTime: TimeInterval = 5
    /// 429 cool-downs, in minutes, for the first, second, third and later refusals in a row.
    private static let backoffMinutes: [Double] = [10, 20, 40, 60]

    @ObservationIgnored private var publish: (ProviderStatus, UsageSnapshot?) -> Void = { _, _ in }
    @ObservationIgnored private var active = false
    /// What DSH's files say.
    @ObservationIgnored private var files = DeepSeekProvider.Setup()
    /// `files` with the signed-in account's API-key pools folded into its pool.
    @ObservationIgnored private var setup = DeepSeekProvider.Setup()
    /// The API-key pools folded into the signed-in account's pool.
    private var folded: Set<String> = []
    /// Whether an API key belongs to the signed-in account, by `pair`.
    @ObservationIgnored private var sameAccount: [String: Bool]
    @ObservationIgnored private var checkingAccounts = false
    @ObservationIgnored private var problems: [String: Pool.Problem] = [:]
    @ObservationIgnored private var readings: [String: BalanceReading]
    @ObservationIgnored private var lastQuery: [String: Date]
    @ObservationIgnored private var cooldown: [String: Date]
    @ObservationIgnored private var backoff: [String: Int]
    /// Transient failures in a row, per pool: no response, or a server error.
    @ObservationIgnored private var retries: [String: Int] = [:]
    /// The latest event whose route bills DeepSeek.
    @ObservationIgnored private var latestRoute: DeepSeekRouteEvent?
    /// The one query scheduled per pool; requests that come before it join it.
    @ObservationIgnored private var scheduled: [String: Timer] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    /// Queries that came due while paused.
    @ObservationIgnored private var missed: Set<String> = []
    /// The latest time a query is owed for a finished turn, per pool: some
    /// query has to start at or after it, so an earlier one does not count.
    /// Kept across launches, so quitting in the meantime does not lose it.
    @ObservationIgnored private var owed: [String: Date] {
        didSet { Self.save(owed, "deepseek.owed") }
    }
    @ObservationIgnored private var home: FileEvents?
    @ObservationIgnored private var logs: DeepSeekSessionLogs?
    /// Per conversation log being written: the routes its replies used, its
    /// last write, and the timer that ends the turn once writing stops.
    @ObservationIgnored private var turns: [String: (routes: Set<String>, lastWrite: Date, quiet: Timer)] = [:]

    private static let log = Logger(subsystem: "dev.jujuanel.overglaze", category: "usage")

    init() {
        readings = Self.load("deepseek.readings") ?? [:]
        lastQuery = Self.load("deepseek.lastQuery") ?? [:]
        cooldown = Self.load("deepseek.cooldown") ?? [:]
        backoff = Self.load("deepseek.backoff") ?? [:]
        latestRoute = Self.load("deepseek.latestRoute")
        owed = Self.load("deepseek.owed") ?? [:]
        sameAccount = Self.load("deepseek.sameAccount") ?? [:]
        files = DeepSeekProvider.setup()
        fold()
        refresh()
    }

    /// Hands the Dock pool's status and reading to `publish`, now and on every change.
    func connect(_ publish: @escaping (ProviderStatus, UsageSnapshot?) -> Void) {
        self.publish = publish
        publishDockPool()
    }

    // MARK: - Lifecycle

    /// Starts watching DSH. At launch a pool is only queried an hour after
    /// its last query, unless there is nothing to show for it yet.
    func start(atLaunch: Bool) {
        guard !active else { return }
        active = true
        home = FileEvents(directory: DeepSeekProvider.home, latency: 1) { [weak self] paths in
            self?.filesChanged(paths)
        }
        let logs = DeepSeekSessionLogs()
        self.logs = logs
        let recent = logs.markAllRead(writtenAfter: latestRoute?.time ?? .distantPast)
        reloadSetup()
        for id in setup.credentials.keys {
            if atLaunch, readings[id] != nil, let last = lastQuery[id] {
                schedule(id, at: last.addingTimeInterval(Self.period), tolerance: 60)
            } else {
                request(id)
            }
            if let due = owed[id] { schedule(id, at: due, tolerance: 1) }
        }
        // The conversations written since Overglaze last looked: a few, at most.
        guard !recent.isEmpty else { return }
        let paths = Array(recent.prefix(latestRoute == nil ? 3 : 8))
        Task {
            let events = await DeepSeekSessionLogs.events(in: paths)
            for event in events { note(event) }
        }
    }

    func stop() {
        active = false
        home = nil
        logs = nil
        for timer in scheduled.values { timer.invalidate() }
        scheduled = [:]
        for turn in turns.values { turn.quiet.invalidate() }
        turns = [:]
        owed = [:]
        missed = []
        retries = [:]
    }

    /// After unlocking or waking: the queries that came due meanwhile.
    func resume(after delay: TimeInterval) {
        let due = missed
        missed = []
        for id in due { request(id, at: .now.addingTimeInterval(delay)) }
    }

    // MARK: - DSH's files

    /// docs/usage-sources.md「4.4 调度」: a conversation log that stops being
    /// written for `turnQuietTime` ends a turn. The credentials or the profile
    /// changing may switch accounts or routes.
    private func filesChanged(_ paths: [String]) {
        for path in Set(paths) where path.hasSuffix("/" + DeepSeekSessionLogs.fileName) {
            sessionWritten(path)
        }
        let watched = [DeepSeekProvider.credentialsFile.path, DeepSeekProvider.profilePatchFile.path]
        if paths.contains(where: watched.contains) { reloadSetup() }
    }

    private func sessionWritten(_ path: String) {
        guard let logs else { return }
        var routes = turns[path]?.routes ?? []
        for event in logs.appended(path) {
            note(event)
            if event.reply, setup.routes[event.route] != nil { routes.insert(event.route) }
        }
        turns[path]?.quiet.invalidate()
        let quiet = Timer(timeInterval: Self.turnQuietTime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.turnEnded(path) }
        }
        RunLoop.main.add(quiet, forMode: .common)
        turns[path] = (routes, .now, quiet)
    }

    /// Follows the latest DeepSeek route chosen or used in any conversation.
    private func note(_ event: DeepSeekRouteEvent) {
        guard setup.routes[event.route] != nil, event.time >= latestRoute?.time ?? .distantPast else { return }
        latestRoute = event
        Self.save(event, "deepseek.latestRoute")
        refresh()
    }

    /// The pools the turn's replies spent are queried three minutes after it.
    private func turnEnded(_ path: String) {
        guard let turn = turns.removeValue(forKey: path) else { return }
        let due = turn.lastWrite.addingTimeInterval(Self.interval)
        for id in Set(turn.routes.compactMap { setup.routes[$0] }) {
            Self.log.debug("deepseek \(id, privacy: .public): a turn ended")
            owed[id] = max(owed[id] ?? due, due)
            schedule(id, at: due, tolerance: 1)
        }
    }

    /// docs/usage-sources.md「多账户」: a pool whose credential now belongs
    /// to another account drops its reading and asks at once; one whose
    /// credential is gone keeps its reading.
    private func reloadSetup() {
        let previous = files
        files = DeepSeekProvider.setup()
        fold()
        for (id, credential) in files.credentials {
            let switched = readings[id].map { $0.account != credential.account } ?? false
            guard switched || previous.credentials[id] != credential else { continue }
            if switched {
                Self.log.notice("deepseek \(id, privacy: .public): the account switched")
                readings[id] = nil
                Self.save(readings, "deepseek.readings")
            }
            problems[id] = nil
            retries[id] = nil
            guard readings[id] == nil else { continue }
            // Another account starts over: the last one's interval does not apply.
            lastQuery[id] = nil
            scheduled.removeValue(forKey: id)?.invalidate()
            request(id)
        }
        for id in previous.credentials.keys where files.credentials[id] == nil {
            Self.log.notice("deepseek \(id, privacy: .public): signed out")
            scheduled.removeValue(forKey: id)?.invalidate()
            owed[id] = nil
        }
        refresh()
        checkAccounts()
    }

    // MARK: - One account, several credentials

    private static func pair(_ signIn: DeepSeekProvider.Credential, _ key: DeepSeekProvider.Credential) -> String {
        signIn.account + ":" + key.account
    }

    /// docs/usage-sources.md「4.1 余额池」: API-key pools of the signed-in
    /// account are one pool with it. A pool folded in stops being queried;
    /// one that comes out again is queried on its own.
    private func fold() {
        let signIn = files.credentials[DeepSeekProvider.signInPoolID]
        let ids = Set(files.credentials.compactMap { id, credential in
            signIn.flatMap { sameAccount[Self.pair($0, credential)] } == true ? id : nil
        })
        let before = folded
        folded = ids
        setup = files.folding(ids)
        for id in ids.subtracting(before) {
            Self.log.notice("deepseek \(id, privacy: .public): folded into the sign-in pool")
            scheduled.removeValue(forKey: id)?.invalidate()
            owed[id] = nil
        }
        for id in before.subtracting(ids) where setup.credentials[id] != nil { request(id) }
    }

    /// Asks the platform which API keys belong to the signed-in account,
    /// once per sign-in and key. When it does not answer, the account's next
    /// query asks again.
    private func checkAccounts() {
        guard active, !paused, !checkingAccounts,
              let signIn = files.credentials[DeepSeekProvider.signInPoolID] else { return }
        let keys = files.credentials.filter { id, credential in
            id != DeepSeekProvider.signInPoolID && sameAccount[Self.pair(signIn, credential)] == nil
        }
        guard !keys.isEmpty else { return }
        checkingAccounts = true
        Task {
            let listed = await DeepSeekProvider().apiKeys(of: signIn)
            checkingAccounts = false
            guard let listed else { return }
            for (id, credential) in keys {
                let same = listed.contains { DeepSeekProvider.key(credential.secret, matches: $0) }
                sameAccount[Self.pair(signIn, credential)] = same
                Self.log.notice("deepseek \(id, privacy: .public): \(same ? "same account as" : "another account than", privacy: .public) the sign-in")
            }
            // Only the pairs DSH holds now are kept.
            let current = files.credentials[DeepSeekProvider.signInPoolID].map { signIn in
                Set(files.credentials.values.map { Self.pair(signIn, $0) })
            } ?? []
            sameAccount = sameAccount.filter { current.contains($0.key) }
            Self.save(sameAccount, "deepseek.sameAccount")
            fold()
            refresh()
            // DSH's credentials may have changed meanwhile.
            checkAccounts()
        }
    }

    // MARK: - Scheduling

    /// Asks for a query of pool `id` no sooner than `date` and no sooner
    /// than `earliestQuery` allows. A request joins the query already
    /// scheduled when that one comes first.
    private func request(_ id: String, at date: Date = .now) {
        schedule(id, at: date, tolerance: 1)
    }

    /// No query comes sooner than the minimum interval after the last one,
    /// nor during a 429 cool-down.
    private func earliestQuery(_ id: String) -> Date {
        max((lastQuery[id] ?? .distantPast).addingTimeInterval(Self.interval), cooldown[id] ?? .distantPast)
    }

    private func schedule(_ id: String, at date: Date, tolerance: TimeInterval) {
        guard active, setup.credentials[id] != nil else { return }
        let due = max(date, earliestQuery(id))
        if let pending = scheduled[id], pending.fireDate <= due { return }
        scheduled[id]?.invalidate()
        // A timer's tolerance only ever delays it, so queries never come
        // closer than the minimum interval.
        let timer = Timer(fire: due, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire(id) }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        scheduled[id] = timer
    }

    private func fire(_ id: String) {
        scheduled[id] = nil
        guard active, setup.credentials[id] != nil else { return }
        guard !paused else {
            missed.insert(id)
            return
        }
        let earliest = earliestQuery(id)
        guard earliest <= .now else {
            schedule(id, at: earliest, tolerance: 1)
            return
        }
        Task { await query(id) }
    }

    private func query(_ id: String) async {
        guard let credential = setup.credentials[id], inFlight.insert(id).inserted else { return }
        defer { inFlight.remove(id) }
        let started = Date.now
        lastQuery[id] = started
        Self.save(lastQuery, "deepseek.lastQuery")
        if let due = owed[id], due <= started { owed[id] = nil }
        Self.log.debug("deepseek \(id, privacy: .public): querying the balance")
        let result = await DeepSeekProvider().fetch(credential)
        guard setup.credentials[id] == credential else {
            // The account switched while the query was out; the new one asks for itself.
            if setup.credentials[id] != nil { request(id) }
            return
        }
        apply(result, to: id, account: credential.account)
        if let due = owed[id] { schedule(id, at: due, tolerance: 1) }
        schedule(id, at: started.addingTimeInterval(nextQueryDelay(id)), tolerance: 60)
    }

    /// The hourly query; after a transient failure, the minimum interval.
    private func nextQueryDelay(_ id: String) -> TimeInterval {
        retries[id] == nil ? Self.period : Self.interval
    }

    private func apply(_ result: DeepSeekProvider.Result, to id: String, account: String) {
        if case .failed(_, transient: true) = result {
            retries[id, default: 0] += 1
        } else {
            retries[id] = nil
        }
        switch result {
        case .balance(let balance, let fetchedAt):
            cooldown[id] = nil
            backoff[id] = nil
            Self.save(cooldown, "deepseek.cooldown")
            Self.save(backoff, "deepseek.backoff")
            problems[id] = nil
            // The platform answers again; ask what it did not answer before.
            if id == DeepSeekProvider.signInPoolID { checkAccounts() }
            // docs/usage-sources.md「读数」: the same account's older reading is not taken.
            if let shown = readings[id], shown.account == account, fetchedAt < shown.fetchedAt { break }
            readings[id] = BalanceReading(balance: balance, fetchedAt: fetchedAt, account: account)
            Self.save(readings, "deepseek.readings")
            Self.log.notice("deepseek \(id, privacy: .public): balance read")
        case .rejected:
            problems[id] = .signIn
        case .rateLimited(let retryAfter):
            let step = min(backoff[id] ?? 0, Self.backoffMinutes.count - 1)
            backoff[id] = step + 1
            let wait = max(retryAfter ?? 0, Self.backoffMinutes[step] * 60)
            cooldown[id] = Date.now.addingTimeInterval(wait)
            Self.save(cooldown, "deepseek.cooldown")
            Self.save(backoff, "deepseek.backoff")
            problems[id] = .failed("DeepSeek 暂时拒绝了查询（请求太频繁），\(Int((wait / 60).rounded(.up))) 分钟后自动重试。")
            schedule(id, at: cooldown[id]!, tolerance: 1)
        case .failed(let message, let transient):
            // One transient failure is retried quietly behind the last reading.
            if !transient || retries[id, default: 0] > 1 || readings[id] == nil { problems[id] = .failed(message) }
        }
        refresh()
    }

    // MARK: - Pools

    /// The latest DeepSeek route chosen or used in DSH; before any, the
    /// default route of new conversations; failing that, the first pool.
    private func automaticPool() -> String? {
        if let route = latestRoute?.route, let id = setup.routes[route] { return id }
        return setup.routes[setup.defaultRoute] ?? setup.credentials.keys.sorted(by: DeepSeekProvider.poolOrder).first
    }

    private func refresh() {
        let auto = automaticPool()
        if auto != autoPoolID {
            autoPoolID = auto
            Self.log.notice("deepseek: automatic pool \(auto ?? "none", privacy: .public)")
        }
        var ids = Set(setup.credentials.keys)
        if let dock = dockPoolID { ids.insert(dock) }
        let next = ids.sorted(by: DeepSeekProvider.poolOrder).map { id in
            Pool(id: id, name: DeepSeekProvider.poolName(id), reading: readings[id],
                 problem: setup.credentials[id] == nil ? .signIn : problems[id])
        }
        if next != pools { pools = next }
        publishDockPool()
    }

    private func publishDockPool() {
        guard let id = dockPoolID, let pool = pools.first(where: { $0.id == id }) else {
            publish(.needsAction(.signIn), nil)
            return
        }
        let snapshot = pool.reading.map { UsageSnapshot(balance: $0.balance, fetchedAt: $0.fetchedAt, account: $0.account) }
        let status: ProviderStatus = switch pool.problem {
        case .signIn: .needsAction(.signIn)
        case .failed(let message): .failed(message)
        case nil: snapshot.map(ProviderStatus.ready) ?? .loading
        }
        publish(status, snapshot)
    }

    // MARK: - Persistence

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func save<T: Encodable>(_ value: T, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
