import SwiftUI

extension TargetApp {
    /// Example data for previews before the first real reading arrives.
    var samplePool: UsagePool {
        UsagePool(id: defaultPoolID ?? rawValue, name: "示例",
                  fiveHour: UsageWindow(kind: .fiveHour, usedPercent: 42, resetsAt: .now.addingTimeInterval(3 * 3600 + 240)),
                  weekly: UsageWindow(kind: .weekly, usedPercent: 31, resetsAt: .now.addingTimeInterval(4 * 86400)))
    }
}

extension Balance {
    var symbol: String { ["CNY": "¥", "USD": "$"][currency] ?? currency + " " }

    /// `¥1,234.56`, cut to cents; negative as `-¥0.42`.
    func money(_ amount: Decimal) -> String {
        let cut = UsageRules.floor(amount, decimals: 2)
        return (cut < 0 ? "-" : "") + symbol + UsageRules.fixed(abs(cut), decimals: 2, grouping: true)
    }
}

/// One balance pool in the same column grid as `UsageMeter`: a label, and
/// the total balance large where a meter has its bar, in the alert level's
/// color once it runs low, with ⓘ after it when the last query failed.
/// Below it, what keeps the pool from updating. When it was read is the
/// app's status line, not repeated here.
struct BalanceMeter: View {
    var pool: DeepSeekMonitor.Pool
    /// The pool's name among several; 余额 for the only one.
    var title: String
    var app: TargetApp
    var settings: AppSettings
    var now: Date
    var compact = false
    var badge: String?
    /// Off where a missing sign-in or key is told elsewhere, under the last reading.
    var showsSignIn = true

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let badge { Badge(text: badge) }
            }
            .font(compact ? .caption : .callout)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                amount
                    .font((compact ? Font.title3 : .title2).weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                if case .failed(let message) = pool.problem {
                    FailureMark(explanation: explanation(message))
                        .font(compact ? .body : .title3)
                }
            }
            if let caption {
                Text(caption.text)
                    .font(compact ? .caption2 : .caption)
                    .foregroundStyle(caption.failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(compact ? 1 : 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var amount: some View {
        if let balance = pool.reading?.balance {
            let level = UsageRules.level(balance: balance.total, alert: settings.balanceAlert(for: app),
                                         warningEnabled: settings.usageWarning)
            Text(balance.money(balance.total))
                .foregroundStyle(level == .normal ? AnyShapeStyle(.primary)
                                                  : AnyShapeStyle(Color(cgColor: Palette.forLevel(level, app: app).deep.cgColor())))
        } else {
            Text("—").foregroundStyle(.tertiary)
        }
    }

    /// A failure is told by ⓘ; in settings its reason is spelled out below too.
    private var caption: (text: String, failed: Bool)? {
        switch pool.problem {
        case .failed(let message):
            return compact ? nil : (message, true)
        case .signIn where showsSignIn || pool.reading == nil:
            return pool.id == DeepSeekProvider.signInPoolID
                ? (compact ? "需要登录" : "在 \(app.displayName) 中登录后更新", false)
                : (compact ? "需要有效的 API Key" : "在 \(app.displayName) 中填入有效的 API Key 后更新", false)
        case .signIn, nil:
            break
        }
        return pool.reading == nil ? ("正在查询…", false) : nil
    }

    private func explanation(_ message: String) -> String {
        guard let reading = pool.reading else { return message }
        return message + "\n现在显示的余额" + updatedText(reading.fetchedAt, now: now) + "。"
    }
}

/// ⓘ after an amount the last query could not bring up to date. Clicking
/// it explains why in a popover; hovering shows the same as a tooltip.
struct FailureMark: View {
    var explanation: String
    @State private var explaining = false

    var body: some View {
        Button { explaining.toggle() } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(.orange)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(explanation)
        .accessibilityLabel("查询失败")
        .accessibilityHint(explanation)
        .popover(isPresented: $explaining, arrowEdge: .bottom) {
            Text(explanation)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 300, alignment: .leading)
                .padding(12)
        }
    }
}

/// A tag after a meter's title, e.g. 自动 for the option picked automatically.
struct Badge: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            .foregroundStyle(Color.accentColor)
            // The capsule does not make its line taller than the lines beside it.
            .padding(.vertical, -1)
    }
}

extension UsageWindow.Kind {
    var title: String {
        switch self {
        case .fiveHour: "5 小时"
        case .weekly: "每周"
        }
    }
}

/// A Claude-style usage bar. The fill uses the same colors as the Dock icon.
struct UsageMeter: View {
    var window: UsageWindow
    var app: TargetApp
    var warningEnabled: Bool
    /// The store's clock; countdowns are measured from it.
    var now: Date
    var compact = false
    /// A tag after the title, e.g. 自动 for the window picked automatically.
    var badge: String?

    private var level: UsageLevel {
        UsageRules.level(used: window.usedPercent, exhausted: window.usedPercent >= 100, warningEnabled: warningEnabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(window.kind.title)
                    .foregroundStyle(.secondary)
                if let badge { Badge(text: badge) }
                Spacer(minLength: 4)
                Text("\(Int(window.usedPercent.rounded()))%")
                    .monospacedDigit()
                    .fontWeight(.medium)
            }
            .font(compact ? .caption : .callout)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(Color(cgColor: Palette.forLevel(level, app: app).deep.cgColor()))
                        .frame(width: max(0, min(1, window.usedPercent / 100)) * proxy.size.width)
                }
            }
            .frame(height: compact ? 4 : 6)
            Text(resetText)
                .font(compact ? .caption2 : .caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var resetText: String {
        guard let resetsAt = window.resetsAt else { return "尚未开始计时" }
        if window.usedPercent >= 100 { return "已用尽，\(UsageRules.countdown(until: resetsAt, now: now)) 后恢复" }
        return "\(UsageRules.countdown(until: resetsAt, now: now)) 后重置"
    }
}

/// What the user can do when an app's usage cannot be read.
struct ProviderCallout: View {
    var app: TargetApp
    var action: ProviderAction?
    var failure: String?
    /// For DeepSeek Harness: the balance pool the Dock shows, which names
    /// what is missing: a sign-in or an API key.
    var poolID: String?
    var perform: (ProviderAction?) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(failure != nil ? Color.orange : .accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action == nil ? "重试" : "打开 \(app.displayName)") { perform(action) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var symbol: String {
        switch action {
        case .openApp: "arrow.up.forward.app.fill"
        case .signIn: "person.crop.circle.badge.questionmark"
        case nil: "exclamationmark.triangle.fill"
        }
    }

    private var title: String {
        switch (app, action) {
        case (.claude, .openApp): "还没有 Claude 的用量数据"
        case (_, .openApp): "\(app.displayName) 没有在运行"
        case (.deepSeek, .signIn) where DeepSeekProvider.isKeyPool(poolID): "API Key 不可用"
        case (.deepSeek, .signIn) where poolID != nil: "DeepSeek 账号没有登录"
        case (_, .signIn): "\(app.displayName) 还没有登录"
        case (_, nil): "读取失败"
        }
    }

    private var message: String {
        switch (app, action) {
        case (.claude, .openApp):
            "Overglaze 读取 Claude 桌面端缓存在本机的用量。打开 Claude 并查看一次用量后即可显示。"
        case (_, .openApp):
            "Overglaze 通过 \(app.displayName) 在本机运行的服务读取额度。打开 \(app.displayName) 后即可显示。"
        case (.deepSeek, .signIn) where DeepSeekProvider.isKeyPool(poolID):
            "DeepSeek Harness 里没有 API Key，或 DeepSeek 拒绝了它。在 DeepSeek Harness 的设置 › 模型中填入有效的 API Key 后即可显示余额。"
        case (.deepSeek, .signIn) where poolID != nil:
            "在 DeepSeek Harness 中登录 DeepSeek 账号后即可显示余额。"
        case (.deepSeek, .signIn):
            "在 DeepSeek Harness 中登录 DeepSeek 账号或填入 API Key 后即可显示余额。"
        case (_, .signIn):
            "请先在 \(app.displayName) 中登录有订阅的账号。"
        case (_, nil):
            failure ?? "请稍后重试。"
        }
    }
}

extension DeepSeekMonitor {
    /// A pool's label: its name among several, 余额 when it is the only one.
    func title(of pool: Pool) -> String { pools.count > 1 ? pool.name : "余额" }
}

/// "刚刚更新" / "更新于 3 分钟前" / "更新于 2 小时前" / "更新于 1 天前".
func updatedText(_ date: Date, now: Date) -> String {
    let minutes = Int(now.timeIntervalSince(date) / 60)
    if minutes < 1 { return "刚刚更新" }
    if minutes < 60 { return "更新于 \(minutes) 分钟前" }
    if minutes < 24 * 60 { return "更新于 \(minutes / 60) 小时前" }
    return "更新于 \(minutes / (24 * 60)) 天前"
}
