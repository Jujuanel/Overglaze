import Foundation

/// What one icon should look like right now, before easing.
nonisolated struct IconTarget: Equatable {
    var fill: Double
    var palette: Palette
    var emphasis: Double
    var countdownVisible: Bool
    var hovering: Bool
    /// Water motion after Reduce Motion has been applied.
    var motion: WaterMotion
    /// Reduce Motion is followed and on: no motion, the level jumps.
    var reduceMotion: Bool
    var label: String?
    var countdown: String?
    var showWater: Bool
    var labelSize: Double
    var countdownFont: Double
    var countdownBar: Double

    /// What an app's icon shows from its latest reading, if it has one.
    @MainActor
    static func make(app: TargetApp, store: UsageStore, settings: AppSettings, hovering: Bool,
                     reduceMotion: Bool) -> IconTarget? {
        if let balance = store.balance(for: app) {
            return make(app: app, balance: balance, settings: settings, hovering: hovering)
        }
        guard let pool = store.pool(for: app, settings: settings) else { return nil }
        return make(app: app, pool: pool, settings: settings, hovering: hovering,
                    reduceMotion: reduceMotion, now: store.now)
    }

    /// docs/design/overlay.md「余额」: the balance label alone, colored by
    /// the app's alert amount.
    @MainActor
    static func make(app: TargetApp, balance: Balance, settings: AppSettings, hovering: Bool) -> IconTarget {
        let level = UsageRules.level(balance: balance.total, alert: settings.balanceAlert(for: app),
                                     warningEnabled: settings.usageWarning)
        return IconTarget(
            fill: 0,
            palette: .forLevel(level, app: app),
            emphasis: level == .normal ? 0 : 1,
            countdownVisible: false,
            hovering: hovering,
            motion: .still,
            reduceMotion: false,
            label: UsageRules.compactAmount(balance.total),
            countdown: nil,
            showWater: false,
            labelSize: settings.labelSize,
            countdownFont: 0,
            countdownBar: 0)
    }

    /// Applies docs/design/overlay.md's rules to a pool and the user's settings.
    @MainActor
    static func make(app: TargetApp, pool: UsagePool, settings: AppSettings, hovering: Bool,
                     reduceMotion: Bool, now: Date) -> IconTarget? {
        guard let shown = UsageRules.display(pool, choice: settings.windowChoice(for: app),
                                             warningEnabled: settings.usageWarning) else { return nil }
        let value = settings.direction == .used ? shown.usedPercent : 100 - shown.usedPercent
        var countdownVisible = settings.countdownMode == .always || hovering
            || (shown.exhausted && settings.keepCountdownWhenExhausted)
            || (settings.usageWarning && shown.level == .danger && settings.keepCountdownInDanger)
        let countdown = shown.window.resetsAt.map { UsageRules.countdown(until: $0, now: now) }
        if countdown == nil { countdownVisible = false }
        let reduced = settings.followReduceMotion && reduceMotion
        let size: (font: Double, bar: Double) = settings.countdownSize == .large ? (0.175, 0.25) : (0.14, 0.21)
        return IconTarget(
            fill: value / 100,
            palette: .forLevel(shown.level, app: app),
            emphasis: shown.level == .normal ? 0 : 1,
            countdownVisible: countdownVisible,
            hovering: hovering,
            // Without water nothing moves, so nothing is redrawn.
            motion: reduced || !settings.showWater ? .still : settings.waterMotion,
            reduceMotion: reduced,
            label: settings.showPercent ? "\(Int(value.rounded()))%" : nil,
            countdown: countdown,
            showWater: settings.showWater,
            labelSize: settings.labelSize,
            countdownFont: size.font,
            countdownBar: size.bar)
    }
}

/// Eases an icon toward its target. Mirrors the preview page so the Dock
/// matches what was reviewed there.
nonisolated struct IconAnimator {
    private(set) var fill: Double?
    private(set) var palette: Palette?
    private(set) var emphasis = 0.0
    private(set) var barAlpha = 0.0
    private(set) var amplitude = 0.0
    private var boost = 0.0
    private(set) var phase = Double.random(in: 0..<10)

    /// Advances by `dt` seconds. Returns whether anything visible changed and
    /// whether another frame is needed.
    mutating func step(toward target: IconTarget, dt: Double) -> (changed: Bool, animating: Bool) {
        var changed = false
        let kColor = 1 - exp(-dt / 0.16)
        let kFill = 1 - exp(-dt / 0.2)

        if fill == nil || target.reduceMotion {
            if fill != target.fill { fill = target.fill; changed = true }
        }
        if var current = fill, abs(current - target.fill) > 0.0005 {
            current += (target.fill - current) * kFill
            fill = current
            boost = min(1, boost + dt * 3)
            changed = true
        } else if fill != target.fill {
            fill = target.fill
            changed = true
        }

        if let current = palette, !current.isClose(to: target.palette) {
            palette = current.approaching(target.palette, by: kColor)
            changed = true
        } else if palette != target.palette {
            palette = target.palette
            changed = true
        }
        if abs(emphasis - target.emphasis) > 0.002 {
            emphasis += (target.emphasis - emphasis) * kColor
            changed = true
        } else if emphasis != target.emphasis {
            emphasis = target.emphasis
            changed = true
        }

        let barTarget = target.countdownVisible ? 1.0 : 0.0
        if barAlpha != barTarget {
            barAlpha = barTarget > barAlpha ? min(1, barAlpha + dt / 0.18) : max(0, barAlpha - dt / 0.22)
            changed = true
        }

        let base: Double = switch target.motion {
        case .always: 1
        case .hover: target.hovering ? 1 : 0
        case .still: 0
        }
        boost *= exp(-dt / 1.2)
        let newAmplitude = target.motion == .still ? 0 : min(1, base + boost)
        if newAmplitude > 0.002 || amplitude > 0.002 { changed = true }
        amplitude = newAmplitude < 0.002 ? 0 : newAmplitude
        phase += dt

        let settled = fill == target.fill && palette == target.palette && emphasis == target.emphasis
            && barAlpha == barTarget && amplitude == 0
        return (changed, !settled)
    }

    func frame(for target: IconTarget) -> IconFrame {
        IconFrame(fill: fill ?? target.fill, palette: palette ?? target.palette, emphasis: emphasis,
                  barAlpha: barAlpha, amplitude: amplitude, phase: phase, showWater: target.showWater,
                  label: target.label, countdown: target.countdown, labelSize: target.labelSize,
                  countdownFont: target.countdownFont, countdownBar: target.countdownBar)
    }
}
