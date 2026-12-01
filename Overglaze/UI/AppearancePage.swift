import ImageIO
import SwiftUI

/// What the preview Dock shows: live data, or a fixed state for trying settings.
private enum PreviewState: String, CaseIterable, Identifiable {
    case live, normal, warning, danger, exhausted
    var id: Self { self }

    var title: String {
        switch self {
        case .live: "实时"
        case .normal: "正常"
        case .warning: "警告"
        case .danger: "危险"
        case .exhausted: "用尽"
        }
    }

    var used: Double? {
        switch self {
        case .live: nil
        case .normal: 37
        case .warning: 81
        case .danger: 93
        case .exhausted: 100
        }
    }
}

struct AppearancePage: View {
    @Bindable var model: AppModel
    @State private var previewState = PreviewState.live
    @State private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    private var settings: AppSettings { model.settings }

    var body: some View {
        @Bindable var bindable = model.settings
        Form {
            Section {
                VStack(spacing: 12) {
                    preview
                    HStack {
                        Picker("预览", selection: $previewState) {
                            ForEach(PreviewState.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 340)
                        Spacer()
                        Text("把指针移到图标上预览悬停效果")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("用量") {
                Toggle("显示水位", isOn: $bindable.showWater)
                Toggle("显示百分比", isOn: $bindable.showPercent)
                if settings.showPercent {
                    Picker("百分比大小", selection: $bindable.percentSize) {
                        Text("小").tag(PercentSize.small)
                        Text("中").tag(PercentSize.medium)
                        Text("大").tag(PercentSize.large)
                    }
                    .pickerStyle(.segmented)
                    .padding(.leading, 16)
                }
                Picker("数值方向", selection: $bindable.direction) {
                    Text("已用").tag(UsageDirection.used)
                    Text("剩余").tag(UsageDirection.remaining)
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("用量警告", isOn: $bindable.usageWarning)
                    Text("已用 75% 变成琥珀色，90% 变成红色，与 Claude 桌面端的用量圆圈一致。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("重置倒计时") {
                Picker("大小", selection: $bindable.countdownSize) {
                    Text("标准").tag(CountdownSize.standard)
                    Text("大").tag(CountdownSize.large)
                }
                .pickerStyle(.segmented)
                Picker("显示方式", selection: $bindable.countdownMode) {
                    Text("悬停显示").tag(CountdownMode.hover)
                    Text("常显").tag(CountdownMode.always)
                }
                .pickerStyle(.segmented)
                if settings.countdownMode == .hover {
                    Toggle("额度用尽时一直显示", isOn: $bindable.keepCountdownWhenExhausted)
                        .padding(.leading, 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("危险档时一直显示", isOn: $bindable.keepCountdownInDanger)
                            .disabled(!settings.usageWarning)
                        if !settings.usageWarning {
                            Text("需要先打开用量警告").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, 16)
                }
            }

            Section {
                Picker("水面动态", selection: $bindable.waterMotion) {
                    Text("持续").tag(WaterMotion.always)
                    Text("悬停时").tag(WaterMotion.hover)
                    Text("静止").tag(WaterMotion.still)
                }
                .pickerStyle(.segmented)
                if settings.waterMotion != .still {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("跟随系统「减弱动态效果」", isOn: $bindable.followReduceMotion)
                        Text("系统当前\(reduceMotion ? "已开启" : "未开启")减弱动态效果。开启后水面保持静止，水位直接变到新值。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 16)
                }
            } header: {
                Text("动态")
            } footer: {
                Text(motionFooter).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("外观")
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
    }

    private var motionFooter: String {
        switch settings.waterMotion {
        case .always: "水面一直轻轻晃动，会持续重绘图标。"
        case .hover: "指针停在图标上时晃动，用量变化时晃一下；其余时间静止，不耗电。"
        case .still: "水面始终是平的，用量变化时水位仍会平滑升降。"
        }
    }

    // MARK: - Preview Dock

    private var preview: some View {
        let now = model.store.now
        let enabled = TargetApp.allCases.filter(settings.enabledApps.contains)
        return HStack(spacing: 4) {
            ForEach(enabled.isEmpty ? TargetApp.allCases : enabled) { app in
                VStack(spacing: 6) {
                    LiveIconView(icon: model.icon(of: app), size: 76) { hovering in
                        if app.quota == .balance {
                            IconTarget.make(app: app, balance: previewBalance(app), settings: settings, hovering: hovering)
                        } else {
                            IconTarget.make(app: app, pool: previewPool(app, now: now), settings: settings,
                                            hovering: hovering, reduceMotion: reduceMotion, now: now)
                        }
                    }
                    .frame(width: 76, height: 76)
                    Circle().fill(.white.opacity(0.7)).frame(width: 4, height: 4)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 5)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
        .padding(.top, 64)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(wallpaper)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var wallpaper: some View {
        if let image = Self.wallpaper {
            Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
        } else {
            LinearGradient(colors: [Color(red: 0.6, green: 0.72, blue: 0.93), Color(red: 0.38, green: 0.47, blue: 0.82)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    /// The desktop picture, downsampled: the full-size file can be tens of megapixels.
    private static let wallpaper: CGImage? = {
        guard let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1400,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }()

    /// A fixed state picks a balance in that alert level (docs/design/app.md「外观页」).
    private func previewBalance(_ app: TargetApp) -> Balance {
        let alert = settings.balanceAlert(for: app)
        let live = model.store.balance(for: app)
        let amount: Double
        switch previewState {
        case .live:
            if let live { return live }
            amount = alert * 5
        case .normal: amount = alert * 5
        case .warning: amount = alert * 0.6
        case .danger: amount = alert * 0.12
        case .exhausted: amount = 0
        }
        return Balance(currency: live?.currency ?? "CNY", toppedUp: Decimal(amount), granted: 0)
    }

    /// A fixed state goes on the window the icon shows; the other one stays lower.
    private func previewPool(_ app: TargetApp, now: Date) -> UsagePool {
        let live = model.store.pool(for: app, settings: settings) ?? app.samplePool
        guard let used = previewState.used else { return live }
        var pool = live
        func lower(_ window: UsageWindow?) -> UsageWindow? {
            window.map { UsageWindow(kind: $0.kind, usedPercent: min($0.usedPercent, used / 2), resetsAt: $0.resetsAt) }
        }
        if settings.windowChoice(for: app) == .fixed(.weekly), let weekly = pool.weekly {
            pool.weekly = UsageWindow(kind: .weekly, usedPercent: used, resetsAt: weekly.resetsAt)
            pool.fiveHour = lower(pool.fiveHour)
        } else {
            let resetsAt = pool.fiveHour?.resetsAt ?? now.addingTimeInterval(2 * 3600 + 14 * 60)
            pool.fiveHour = UsageWindow(kind: .fiveHour, usedPercent: used, resetsAt: resetsAt)
            pool.weekly = lower(pool.weekly)
        }
        return pool
    }
}

struct GeneralPage: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section("权限") {
                permissionRow(title: "辅助功能", symbol: "accessibility",
                              detail: "找到 Dock 中图标的位置，并在指针悬停时显示倒计时。",
                              granted: model.dock.trusted) {
                    model.dock.requestAccess()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }

            Section("启动") {
                Toggle("登录时打开 Overglaze", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }))
            }

            Section("更新") {
                @Bindable var updater = model.updater
                Toggle(isOn: $updater.automaticallyChecks) {
                    Text("自动检查更新")
                    Text("每天检查一次。有新版本时提示你，由你决定是否安装。")
                }
                LabeledContent("版本") {
                    HStack(spacing: 12) {
                        Text(updater.version)
                        Button("检查更新…") { updater.checkForUpdates() }
                            .disabled(!updater.canCheck)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("通用")
    }

    private func permissionRow(title: String, symbol: String, detail: String, granted: Bool,
                               grant: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Label("已允许", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.green)
            } else {
                Button("允许…", action: grant)
            }
        }
    }
}
