import Foundation
import Observation

/// The Coding Agent desktop apps Overglaze draws on.
nonisolated enum TargetApp: String, CaseIterable, Identifiable, Sendable {
    case claude
    case antigravity
    case deepSeek = "deepseek"

    /// How the app's service limits use (docs/quota-shapes.md).
    enum Quota { case windows, balance }

    /// Where its readings come from (docs/usage-sources.md「一、取数规则」).
    enum Source { case localData, localService, officialAPI }

    var id: String { rawValue }

    var bundleIdentifier: String {
        switch self {
        case .claude: "com.anthropic.claudefordesktop"
        case .antigravity: "com.google.antigravity"
        case .deepSeek: "com.deepseek.dsh"
        }
    }

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .antigravity: "Antigravity"
        case .deepSeek: "DeepSeek Harness"
        }
    }

    var quota: Quota { self == .deepSeek ? .balance : .windows }

    var source: Source {
        switch self {
        case .claude: .localData
        case .antigravity: .localService
        case .deepSeek: .officialAPI
        }
    }

    /// Readings only come in while the app runs, so the user is asked to
    /// open it to bring them up to date.
    var updatesWhileRunning: Bool { source != .officialAPI }

    /// The pool an icon shows until the user picks another one.
    var defaultPoolID: String? {
        switch self {
        case .claude: ClaudeProvider.allModelsPoolID
        case .antigravity: AntigravityProvider.geminiPoolID
        case .deepSeek: nil
        }
    }

    static let windowApps = allCases.filter { $0.quota == .windows }
}

enum UsageDirection: String, CaseIterable, Identifiable { case used, remaining; var id: Self { self } }
enum PercentSize: String, CaseIterable, Identifiable { case small, medium, large; var id: Self { self } }
enum CountdownSize: String, CaseIterable, Identifiable { case standard, large; var id: Self { self } }
enum CountdownMode: String, CaseIterable, Identifiable { case hover, always; var id: Self { self } }
enum WaterMotion: String, CaseIterable, Identifiable { case always, hover, still; var id: Self { self } }

/// Everything the user can change. Defaults follow docs/design/overlay.md「设置项」.
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    var showWater: Bool { didSet { save(showWater, "showWater") } }
    var showPercent: Bool { didSet { save(showPercent, "showPercent") } }
    var percentSize: PercentSize { didSet { save(percentSize.rawValue, "percentSize") } }
    var direction: UsageDirection { didSet { save(direction.rawValue, "direction") } }
    var usageWarning: Bool { didSet { save(usageWarning, "usageWarning") } }
    var countdownSize: CountdownSize { didSet { save(countdownSize.rawValue, "countdownSize") } }
    var countdownMode: CountdownMode { didSet { save(countdownMode.rawValue, "countdownMode") } }
    var keepCountdownWhenExhausted: Bool { didSet { save(keepCountdownWhenExhausted, "keepCountdownWhenExhausted") } }
    var keepCountdownInDanger: Bool { didSet { save(keepCountdownInDanger, "keepCountdownInDanger") } }
    var waterMotion: WaterMotion { didSet { save(waterMotion.rawValue, "waterMotion") } }
    var followReduceMotion: Bool { didSet { save(followReduceMotion, "followReduceMotion") } }

    /// Per app: whether it is read and its Dock icon drawn on, and which pool
    /// it shows. Turned-off apps are stored, so an app added later starts on.
    var disabledApps: Set<TargetApp> { didSet { save(disabledApps.map(\.rawValue).sorted(), "disabledApps") } }
    var enabledApps: Set<TargetApp> {
        get { Set(TargetApp.allCases).subtracting(disabledApps) }
        set { disabledApps = Set(TargetApp.allCases).subtracting(newValue) }
    }
    var poolSelection: [TargetApp: String] {
        didSet { save(Dictionary(uniqueKeysWithValues: poolSelection.map { ($0.key.rawValue, $0.value) }), "poolSelection") }
    }
    /// Per app: its icon shows the weekly window instead of the 5-hour one.
    var weeklyApps: Set<TargetApp> { didSet { save(weeklyApps.map(\.rawValue).sorted(), "weeklyApps") } }
    /// Per app: its icon shows whichever window is more used.
    var autoWindowApps: Set<TargetApp> { didSet { save(autoWindowApps.map(\.rawValue).sorted(), "autoWindowApps") } }
    /// On while every app with windows switches automatically; setting it sets them all.
    var autoWindowForAllApps: Bool {
        get { autoWindowApps.isSuperset(of: TargetApp.windowApps) }
        set { autoWindowApps = newValue ? Set(TargetApp.windowApps) : [] }
    }
    /// Per balance app: below this amount its icon warns (docs/design/overlay.md「余额」).
    var balanceAlerts: [TargetApp: Double] {
        didSet { save(Dictionary(uniqueKeysWithValues: balanceAlerts.map { ($0.key.rawValue, $0.value) }), "balanceAlerts") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func value<T>(_ key: String, _ fallback: T) -> T { defaults.object(forKey: key) as? T ?? fallback }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }
        showWater = value("showWater", true)
        showPercent = value("showPercent", true)
        percentSize = choice("percentSize", .medium)
        direction = choice("direction", .used)
        usageWarning = value("usageWarning", true)
        countdownSize = choice("countdownSize", .standard)
        countdownMode = choice("countdownMode", .hover)
        keepCountdownWhenExhausted = value("keepCountdownWhenExhausted", true)
        keepCountdownInDanger = value("keepCountdownInDanger", true)
        waterMotion = choice("waterMotion", .hover)
        followReduceMotion = value("followReduceMotion", true)
        let pools = defaults.dictionary(forKey: "poolSelection") as? [String: String] ?? [:]
        poolSelection = Dictionary(uniqueKeysWithValues: pools.compactMap { key, value in
            TargetApp(rawValue: key).map { ($0, value) }
        })
        func apps(_ key: String) -> Set<TargetApp> {
            Set(defaults.stringArray(forKey: key)?.compactMap(TargetApp.init(rawValue:)) ?? [])
        }
        disabledApps = apps("disabledApps")
        weeklyApps = apps("weeklyApps")
        autoWindowApps = apps("autoWindowApps")
        let alerts = defaults.dictionary(forKey: "balanceAlerts") as? [String: Double] ?? [:]
        balanceAlerts = Dictionary(uniqueKeysWithValues: alerts.compactMap { key, value in
            TargetApp(rawValue: key).map { ($0, value) }
        })
    }

    func poolID(for app: TargetApp) -> String? { poolSelection[app] ?? app.defaultPoolID }

    /// The label's font size as a fraction of the icon body (docs/design/overlay.md「设置项」).
    var labelSize: Double { [PercentSize.small: 0.15, .medium: 0.19, .large: 0.23][percentSize]! }

    static let defaultBalanceAlert = 10.0

    func balanceAlert(for app: TargetApp) -> Double { balanceAlerts[app] ?? Self.defaultBalanceAlert }

    /// docs/design/overlay.md「显示哪个额度」.
    func windowChoice(for app: TargetApp) -> WindowChoice {
        if autoWindowApps.contains(app) { return .auto }
        return .fixed(weeklyApps.contains(app) ? .weekly : .fiveHour)
    }

    /// Reads every setting, so `withObservationTracking` hears about any change.
    func touchAll() {
        _ = (showWater, showPercent, percentSize, direction, usageWarning, countdownSize, countdownMode,
             keepCountdownWhenExhausted, keepCountdownInDanger, waterMotion, followReduceMotion,
             disabledApps, poolSelection, weeklyApps, autoWindowApps, balanceAlerts)
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
}
