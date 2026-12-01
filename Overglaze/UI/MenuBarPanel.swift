import SwiftUI

/// The menu bar window: the usage of every app turned on in settings.
/// Opening it reads them all again.
struct MenuBarPanel: View {
    var model: AppModel
    @Environment(\.openWindow) private var openWindow

    private var apps: [TargetApp] { TargetApp.allCases.filter(model.settings.enabledApps.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.dock.trusted {
                Button {
                    openSettings(.general)
                } label: {
                    Label("需要辅助功能权限才能在 Dock 上显示", systemImage: "hand.raised.fill")
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider()
            }
            if let version = model.updater.pending {
                Button {
                    model.updater.checkForUpdates()
                } label: {
                    Label("Overglaze \(version) 可以更新了，点击查看", systemImage: "arrow.down.circle.fill")
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider()
            }
            if apps.isEmpty {
                Button {
                    openSettings(.apps)
                } label: {
                    Text("没有打开用量显示的 App，点击到设置中打开")
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            ForEach(apps) { app in
                MenuAppRow(app: app, model: model) { openSettings(.apps) }
                if app != apps.last { Divider().padding(.leading, 56) }
            }
            Divider()
            HStack {
                Button("设置…") { openSettings(model.settingsPage ?? .apps) }
                    .keyboardShortcut(",")
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 340)
        .onAppear { model.store.requestAll() }
    }

    private func openSettings(_ page: SettingsPage) {
        model.settingsPage = page
        openWindow(id: "settings")
        NSApp.activate()
    }
}

private struct MenuAppRow: View {
    var app: TargetApp
    var model: AppModel
    var showDetails: () -> Void

    private var pool: UsagePool? { model.store.pool(for: app, settings: model.settings) }
    private var balancePools: [DeepSeekMonitor.Pool] { model.store.deepSeek.pools }
    private var status: ProviderStatus? { model.store.status[app] }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let icon = model.icon(of: app) {
                Image(nsImage: icon).resizable().frame(width: 32, height: 32)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(app.displayName).fontWeight(.semibold)
                    if let pool, model.store.pools(for: app).count > 1 {
                        Text(pool.name).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let fetched = model.store.snapshot[app]?.fetchedAt {
                        Text(updatedText(fetched, now: model.store.now)).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                if app.quota == .balance, !balancePools.isEmpty {
                    let dock = model.store.deepSeek.dockPoolID
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(balancePools) { pool in
                            BalanceMeter(pool: pool, title: model.store.deepSeek.title(of: pool), app: app, settings: model.settings, now: model.store.now, compact: true,
                                         badge: balancePools.count > 1 && pool.id == dock ? "Dock" : nil,
                                         showsSignIn: pool.id != dock)
                        }
                    }
                    if model.store.snapshot[app] != nil { hintButton }
                } else if let pool {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(pool.windows, id: \.kind) { window in
                            UsageMeter(window: window, app: app, warningEnabled: model.settings.usageWarning,
                                       now: model.store.now, compact: true)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    hintButton
                } else {
                    Button(action: showDetails) {
                        Text(message).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var hintButton: some View {
        if let hint {
            Button(action: hint.action) {
                Text(hint.text).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(hint.failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
    }

    /// Under the last reading, when it cannot be brought up to date right now.
    private var hint: (text: String, failed: Bool, action: () -> Void)? {
        switch status {
        case .needsAction(.openApp): ("打开 \(app.displayName) 以更新", false, { model.open(app) })
        case .needsAction(.signIn) where app == .deepSeek && DeepSeekProvider.isKeyPool(model.store.deepSeek.dockPoolID):
            ("在 \(app.displayName) 中填入有效的 API Key 以更新", false, { model.open(app) })
        case .needsAction(.signIn): ("在 \(app.displayName) 中登录以更新", false, { model.open(app) })
        // A balance's failure is the ⓘ after it.
        case .failed where app.quota == .balance: nil
        case .failed: ("读取失败，点击查看", true, showDetails)
        default: nil
        }
    }

    private var message: String {
        if model.url(of: app) == nil { return "没有安装 \(app.displayName)" }
        switch status {
        case .needsAction(.openApp): return "打开 \(app.displayName) 后显示用量"
        case .needsAction(.signIn): return "请先在 \(app.displayName) 中登录"
        case .failed(let message): return "读取失败：\(message)"
        default: return "正在读取…"
        }
    }
}
