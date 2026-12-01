import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @FocusState private var sidebarFocused: Bool

    var body: some View {
        NavigationSplitView {
            List(selection: $model.settingsPage) {
                Label("应用", systemImage: "square.grid.2x2").tag(SettingsPage.apps)
                Label("外观", systemImage: "drop.halffull").tag(SettingsPage.appearance)
                Label("通用", systemImage: "gearshape").tag(SettingsPage.general)
            }
            .focused($sidebarFocused)
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 240)
        } detail: {
            switch model.settingsPage {
            case .apps, nil: AppsPage(model: model)
            case .appearance: AppearancePage(model: model)
            case .general: GeneralPage(model: model)
            }
        }
        .frame(minWidth: 760, idealWidth: 800, minHeight: 560, idealHeight: 620)
        .onAppear {
            // Shown in the Dock and ⌘Tab while the window is open.
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            // Otherwise the first text field takes focus and scrolls the page to it.
            sidebarFocused = true
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }
}

/// Explains why Accessibility is needed, wherever overlays depend on it.
struct AccessibilityBanner: View {
    var dock: DockTracker

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised.fill").font(.title2).foregroundStyle(.orange).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text("需要辅助功能权限").font(.headline)
                Text("Overglaze 通过辅助功能找到 Dock 中图标的位置，才能把用量画在图标上。它只读取 Dock 的布局，不读取其他 App 的内容。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("打开辅助功能设置") {
                    dock.requestAccess()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Apps page

/// Every app on one page (docs/design/app.md「应用页」). Opening it reads the
/// apps that are turned on.
private struct AppsPage: View {
    @Bindable var model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            if !model.dock.trusted {
                Section { AccessibilityBanner(dock: model.dock) }
            }
            Section {
                Toggle(isOn: $settings.autoWindowForAllApps) {
                    Text("所有 App 自动切换")
                    Text("Dock 图标显示 5 小时和每周中用量较高的那个")
                }
            }
            ForEach(TargetApp.allCases) { app in
                AppSection(app: app, model: model)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("应用")
        .onAppear { model.store.requestAll() }
    }
}

private struct AppSection: View {
    var app: TargetApp
    @Bindable var model: AppModel

    private var settings: AppSettings { model.settings }
    private var enabled: Bool { settings.enabledApps.contains(app) }
    private var installed: Bool { model.url(of: app) != nil }
    private var status: ProviderStatus { model.store.status[app] ?? .idle }
    private var snapshot: UsageSnapshot? { model.store.snapshot[app] }
    private var pool: UsagePool? { model.store.pool(for: app, settings: settings) }
    private var balancePoolID: String? { app == .deepSeek ? model.store.deepSeek.dockPoolID : nil }
    /// DeepSeek Harness is signed in but the pool the Dock shows has no usable API key.
    private var keyMissing: Bool { DeepSeekProvider.isKeyPool(balancePoolID) }

    var body: some View {
        Section {
            header
            if enabled, installed {
                prompt
                if app.quota == .balance {
                    if !model.store.deepSeek.pools.isEmpty { balancePools }
                    if model.store.deepSeek.pools.count > 1 { balanceAutoToggle }
                    alertRow
                } else if let pool {
                    if model.store.pools(for: app).count > 1 { poolPicker }
                    meters(pool)
                    if pool.fiveHour != nil, pool.weekly != nil { autoToggle }
                }
            }
        } footer: {
            if let footer {
                Text(footer).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Header

    /// The whole row is the switch's label, so the form lays it out and
    /// Accessibility can press the switch.
    private var header: some View {
        Toggle(isOn: Binding(
            get: { enabled },
            set: { on in
                if on { settings.enabledApps.insert(app) } else { settings.enabledApps.remove(app) }
            })) {
            HStack(spacing: 14) {
                LiveIconView(icon: model.icon(of: app), size: 52) { hovering in
                    guard enabled else { return nil }
                    return IconTarget.make(app: app, store: model.store, settings: settings, hovering: hovering,
                                           reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                }
                .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.displayName).font(.headline)
                    HStack(spacing: 6) {
                        if enabled, status == .loading, snapshot == nil {
                            ProgressView().controlSize(.mini)
                        }
                        Text(statusLine).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text("在 Dock 上显示").foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            // The form lines the switch up with this baseline; centre it on the row.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
        }
        .toggleStyle(.switch)
        .accessibilityLabel("在 Dock 图标上显示 \(app.displayName) 的用量")
    }

    private var statusLine: String {
        if !installed { return "没有安装 \(app.displayName) 桌面端" }
        if !enabled { return "已关闭：不读取用量，Dock 图标上不显示" }
        if let snapshot { return updatedText(snapshot.fetchedAt, now: model.store.now) }
        switch status {
        case .needsAction(.openApp): return "等待 \(app.displayName) 运行"
        case .needsAction(.signIn): return keyMissing ? "API Key 不可用" : "未登录"
        case .failed: return "读取失败"
        default: return "正在读取…"
        }
    }

    // MARK: Prompt

    /// What keeps the reading from being current. With a last reading on
    /// screen it is one line; without one it explains what to do.
    @ViewBuilder
    private var prompt: some View {
        switch status {
        case .needsAction(let action) where snapshot != nil:
            let reading = app.quota == .balance ? "余额" : "用量"
            let fix = keyMissing ? "填入有效的 API Key" : "登录"
            HStack {
                Text(action == .openApp ? "现在显示的是上次的\(reading)，打开 \(app.displayName) 后自动更新。"
                                        : "现在显示的是上次的\(reading)，在 \(app.displayName) 中\(fix)后自动更新。")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("打开 \(app.displayName)") { model.open(app) }
            }
        case .needsAction(let action):
            ProviderCallout(app: app, action: action, failure: nil, poolID: balancePoolID) { _ in model.open(app) }
        case .failed where app.quota == .balance:
            // The pool's column tells it, with ⓘ after the amount.
            EmptyView()
        case .failed(let message):
            ProviderCallout(app: app, action: nil, failure: message) { _ in model.store.request(app) }
        default:
            EmptyView()
        }
    }

    // MARK: Quota

    private var poolPicker: some View {
        Picker("额度池", selection: Binding(
            get: { pool?.id ?? "" },
            set: { settings.poolSelection[app] = $0 })) {
            ForEach(model.store.pools(for: app)) { pool in
                Text(pool.name).tag(pool.id)
            }
        }
        .pickerStyle(.menu)
    }

    /// With both windows, each meter is an option for the Dock icon. While
    /// switching automatically, the mark follows the more used window.
    private func meters(_ pool: UsagePool) -> some View {
        let choice = settings.windowChoice(for: app)
        let shown: UsageWindow.Kind? = switch choice {
        case .fixed(let kind): kind
        case .auto: UsageRules.pick(pool, choice: .auto)?.window.kind
        }
        let options = pool.fiveHour != nil && pool.weekly != nil
        return HStack(alignment: .top, spacing: 20) {
            ForEach(pool.windows, id: \.kind) { window in
                let selected = options ? window.kind == shown : nil
                MeterOption(shown: selected,
                            help: choice == .auto ? "改为固定显示\(window.kind.title)用量，关闭自动切换"
                                                  : "在 Dock 图标上显示\(window.kind.title)用量") {
                    // Picking a window by hand ends automatic switching.
                    settings.autoWindowApps.remove(app)
                    if window.kind == .weekly { settings.weeklyApps.insert(app) } else { settings.weeklyApps.remove(app) }
                } meter: {
                    UsageMeter(window: window, app: app, warningEnabled: settings.usageWarning, now: model.store.now,
                               badge: selected == true && choice == .auto ? "自动" : nil)
                }
                .frame(maxWidth: .infinity)
            }
            if pool.windows.count == 1 { Spacer().frame(maxWidth: .infinity) }
        }
        .padding(.vertical, 4)
    }

    // MARK: Balance

    /// Each pool's balance; with more than one, each is an option for the
    /// Dock icon, and while switching automatically the mark follows the pool
    /// DeepSeek Harness used last.
    private var balancePools: some View {
        let monitor = model.store.deepSeek
        let automatic = settings.poolSelection[app] == nil
        return HStack(alignment: .top, spacing: 20) {
            ForEach(monitor.pools) { pool in
                let selected = monitor.pools.count > 1 ? pool.id == monitor.dockPoolID : nil
                MeterOption(shown: selected,
                            help: automatic ? "改为固定显示\(pool.name)的余额，关闭自动切换"
                                            : "在 Dock 图标上显示\(pool.name)的余额") {
                    settings.poolSelection[app] = pool.id
                } meter: {
                    BalanceMeter(pool: pool, title: monitor.title(of: pool), app: app, settings: settings, now: model.store.now,
                                 badge: selected == true && automatic ? "自动" : nil,
                                 showsSignIn: pool.id != monitor.dockPoolID)
                }
                .frame(maxWidth: .infinity)
            }
            if monitor.pools.count == 1 { Spacer().frame(maxWidth: .infinity) }
        }
        .padding(.vertical, 4)
    }

    private var balanceAutoToggle: some View {
        Toggle(isOn: Binding(
            get: { settings.poolSelection[app] == nil },
            set: { on in settings.poolSelection[app] = on ? nil : model.store.deepSeek.dockPoolID })) {
            Text("自动切换")
            Text("Dock 图标显示 \(app.displayName) 最近使用的账户")
        }
    }

    /// docs/design/overlay.md「余额」: the amount below which the icon warns.
    private var alertRow: some View {
        let symbol = model.store.balance(for: app)?.symbol ?? "¥"
        return LabeledContent {
            HStack(spacing: 4) {
                Text(symbol).foregroundStyle(.secondary)
                TextField("余额提醒", value: Binding(
                    get: { settings.balanceAlert(for: app) },
                    set: { settings.balanceAlerts[app] = max(0, $0) }),
                          format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
            }
        } label: {
            Text("余额提醒")
            Text("余额低于它时图标变琥珀色，低于它的五分之一时变红色。需要在外观中打开用量警告。")
        }
    }

    private var autoToggle: some View {
        Toggle(isOn: Binding(
            get: { settings.autoWindowApps.contains(app) },
            set: { on in
                if on { settings.autoWindowApps.insert(app) } else { settings.autoWindowApps.remove(app) }
            })) {
            Text("自动切换")
            Text("Dock 图标显示用量较高的那个")
        }
    }

    private var footer: String? {
        guard enabled, installed else { return nil }
        guard model.dock.trusted, model.dock.tiles[app] == nil else { return nil }
        return "\(app.displayName) 不在 Dock 中。把它固定到 Dock 或打开它，用量就会显示在图标上。"
    }
}

/// A meter the Dock icon can show. `shown` marks whether it does; nil when
/// there is nothing to choose between. Any option can be picked at any time.
private struct MeterOption<Meter: View>: View {
    var shown: Bool?
    var help: String
    var select: () -> Void
    @ViewBuilder var meter: Meter

    var body: some View {
        if let shown {
            Button(action: select) { content(shown) }
                .buttonStyle(.plain)
                .help(help)
                .accessibilityAddTraits(shown ? .isSelected : [])
        } else {
            content(nil)
        }
    }

    private func content(_ shown: Bool?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let shown {
                Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(shown ? Color.accentColor : .secondary)
            }
            meter
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
