import CryptoKit
import Foundation

/// One rolling limit window as the service reports it.
nonisolated struct UsageWindow: Equatable, Codable, Sendable {
    enum Kind: Codable, Sendable { case fiveHour, weekly }

    var kind: Kind
    /// Percent of the window already used, 0...100.
    var usedPercent: Double
    /// Nil while the window has not started (nothing used yet).
    var resetsAt: Date?
}

nonisolated extension UsageWindow {
    /// A window whose reset time has passed is empty again, even before the
    /// next reading arrives (the app may be closed).
    func current(at now: Date) -> UsageWindow {
        guard let resetsAt, resetsAt <= now else { return self }
        return UsageWindow(kind: kind, usedPercent: 0, resetsAt: nil)
    }
}

/// An independent quota pool. Each pool has its own 5-hour and weekly limits.
nonisolated struct UsagePool: Identifiable, Equatable, Codable, Sendable {
    var id: String
    var name: String
    var fiveHour: UsageWindow?
    var weekly: UsageWindow?

    var windows: [UsageWindow] { [fiveHour, weekly].compactMap { $0 } }

    nonisolated func current(at now: Date = .now) -> UsagePool {
        var pool = self
        pool.fiveHour = fiveHour?.current(at: now)
        pool.weekly = weekly?.current(at: now)
        return pool
    }
}

/// A prepaid account balance in one currency.
nonisolated struct Balance: Equatable, Codable, Sendable {
    /// ISO 4217 code, e.g. `CNY`.
    var currency: String
    var toppedUp: Decimal
    var granted: Decimal

    var total: Decimal { toppedUp + granted }
}

/// One query of a prepaid account.
nonisolated struct BalanceReading: Equatable, Codable, Sendable {
    var balance: Balance
    var fetchedAt: Date
    /// docs/usage-sources.md「多账户」.
    var account: String
}

/// One reading of an app's limits: rolling windows in pools, or a balance.
nonisolated struct UsageSnapshot: Equatable, Codable, Sendable {
    var pools: [UsagePool] = []
    var balance: Balance?
    var fetchedAt: Date
    /// The account the reading belongs to (docs/usage-sources.md「多账户」);
    /// nil when the source does not say.
    var account: String?

    /// A digest that tells accounts apart without keeping their IDs or secrets.
    static func accountID(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// What a provider can tell the user right now.
nonisolated enum ProviderStatus: Equatable, Sendable {
    case idle
    case loading
    case ready(UsageSnapshot)
    /// The provider needs something from the user before it can read usage.
    case needsAction(ProviderAction)
    case failed(String)

    var snapshot: UsageSnapshot? {
        if case .ready(let snapshot) = self { return snapshot }
        return nil
    }
    /// For logs: shape only, never account details.
    var logDescription: String {
        switch self {
        case .idle: "idle"
        case .loading: "loading"
        case .ready(let snapshot) where snapshot.balance != nil:
            "ready balance"
        case .ready(let snapshot):
            "ready " + snapshot.pools.map { pool in
                "\(pool.id)[" + pool.windows.map { "\($0.kind == .fiveHour ? "5h" : "7d") \(Int($0.usedPercent))%" }
                    .joined(separator: ", ") + "]"
            }.joined(separator: " ")
        case .needsAction(let action): "needs \(action)"
        case .failed(let message): "failed \(message)"
        }
    }
}

nonisolated enum ProviderAction: Equatable, Sendable {
    /// The app has to run so its local data or service is available.
    case openApp
    /// The app is not signed in, or holds no credential for the account it uses.
    case signIn
}

// MARK: - Display rules (docs/design/overlay.md「显示哪个额度」)

nonisolated enum UsageLevel: Sendable { case normal, warning, danger }

/// Which window an app's icon shows when none is used up.
nonisolated enum WindowChoice: Equatable, Sendable {
    case fixed(UsageWindow.Kind)
    /// Whichever window is more used.
    case auto
}

/// The window an icon shows, and how it should look.
nonisolated struct DisplayedUsage: Equatable, Sendable {
    var window: UsageWindow
    var exhausted: Bool
    var level: UsageLevel

    var usedPercent: Double { min(100, max(0, window.usedPercent)) }
}

nonisolated enum UsageRules {
    static let warningAt = 75.0
    static let dangerAt = 90.0

    /// Any full window wins, the one that resets last first. Otherwise the
    /// chosen window, or with `.auto` the more used one (the 5-hour one on a
    /// tie); a window the pool lacks gives way to the other.
    static func pick(_ pool: UsagePool, choice: WindowChoice) -> (window: UsageWindow, exhausted: Bool)? {
        let full = pool.windows.filter { $0.usedPercent >= 100 }
        if let blocking = full.max(by: { ($0.resetsAt ?? .distantPast) < ($1.resetsAt ?? .distantPast) }) {
            return (blocking, true)
        }
        guard let five = pool.fiveHour else { return pool.weekly.map { ($0, false) } }
        guard let week = pool.weekly else { return (five, false) }
        switch choice {
        case .fixed(.fiveHour): return (five, false)
        case .fixed(.weekly): return (week, false)
        case .auto: return (week.usedPercent > five.usedPercent ? week : five, false)
        }
    }

    static func level(used: Double, exhausted: Bool, warningEnabled: Bool) -> UsageLevel {
        guard warningEnabled else { return .normal }
        if exhausted || used >= dangerAt { return .danger }
        if used >= warningAt { return .warning }
        return .normal
    }

    /// docs/design/overlay.md「余额」: below the alert amount is a warning,
    /// below a fifth of it danger; nothing left is danger too.
    static func level(balance: Decimal, alert: Double, warningEnabled: Bool) -> UsageLevel {
        guard warningEnabled else { return .normal }
        let amount = NSDecimalNumber(decimal: balance).doubleValue
        if amount <= 0 || amount < alert / 5 { return .danger }
        if amount < alert { return .warning }
        return .normal
    }

    /// Money is cut, never rounded up, to `decimals` places: a balance never
    /// shows more than there is (DeepSeek shows 12.4774 as 12.47 too).
    static func floor(_ amount: Decimal, decimals: Int) -> Decimal {
        var source = amount
        var result = Decimal()
        NSDecimalRound(&result, &source, decimals, .down)
        return result
    }

    /// `amount` with exactly `decimals` places, e.g. `8.30`.
    static func fixed(_ amount: Decimal, decimals: Int, grouping: Bool = false) -> String {
        amount.formatted(.number.precision(.fractionLength(decimals))
            .grouping(grouping ? .automatic : .never).locale(Locale(identifier: "en_US")))
    }

    /// The balance on an icon, at most four characters before any minus
    /// sign: `0.42`, `20.7`, `142`, `1.2k`, `12k`, `2.5M`.
    static func compactAmount(_ amount: Decimal) -> String {
        let tiers: [(below: Decimal, divisor: Decimal, decimals: Int, suffix: String)] = [
            (10, 1, 2, ""), (100, 1, 1, ""), (1_000, 1, 0, ""),
            (10_000, 1_000, 1, "k"), (1_000_000, 1_000, 0, "k"),
            (10_000_000, 1_000_000, 1, "M"),
        ]
        for tier in tiers {
            let cut = floor(amount / tier.divisor, decimals: tier.decimals)
            // A debt cut further from zero can reach the next tier.
            guard abs(cut) * tier.divisor < tier.below else { continue }
            return fixed(cut, decimals: tier.decimals) + tier.suffix
        }
        return fixed(floor(amount / 1_000_000, decimals: 0), decimals: 0) + "M"
    }

    static func display(_ pool: UsagePool, choice: WindowChoice, warningEnabled: Bool) -> DisplayedUsage? {
        guard let (window, exhausted) = pick(pool, choice: choice) else { return nil }
        let used = min(100, max(0, window.usedPercent))
        return DisplayedUsage(window: window, exhausted: exhausted,
                              level: level(used: used, exhausted: exhausted, warningEnabled: warningEnabled))
    }

    /// `1d 18h`, `19h 0m`, `45m` (minutes round up).
    static func countdown(until date: Date, now: Date = .now) -> String {
        let seconds = max(0, date.timeIntervalSince(now))
        let day = 86_400.0, hour = 3_600.0
        if seconds >= day {
            return "\(Int(seconds / day))d \(Int(seconds.truncatingRemainder(dividingBy: day) / hour))h"
        }
        if seconds >= hour {
            return "\(Int(seconds / hour))h \(Int(seconds.truncatingRemainder(dividingBy: hour) / 60))m"
        }
        return "\(max(1, Int((seconds / 60).rounded(.up))))m"
    }
}
