import CoreGraphics

nonisolated struct RGB: Equatable, Sendable {
    var r: Double, g: Double, b: Double

    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xff); g = Double((hex >> 8) & 0xff); b = Double(hex & 0xff)
    }

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    func cgColor(alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: alpha)
    }

    func approaching(_ target: RGB, by k: Double) -> RGB {
        RGB(r: r + (target.r - r) * k, g: g + (target.g - g) * k, b: b + (target.b - b) * k)
    }

    func isClose(to other: RGB) -> Bool {
        abs(r - other.r) < 0.5 && abs(g - other.g) < 0.5 && abs(b - other.b) < 0.5
    }
}

/// The water runs from `surface` to `deep`. The percentage label and the
/// countdown bar are `shade` laid over the icon at partial opacity, so all
/// three elements share the water's hue (docs/design/overlay.md「图标元素」).
nonisolated struct Palette: Equatable, Sendable {
    var surface: RGB, deep: RGB, shade: RGB

    static func app(_ app: TargetApp) -> Palette {
        switch app {
        case .claude: Palette(surface: RGB(0xE8B8A0), deep: RGB(0xB84A26), shade: RGB(0x833214))
        case .antigravity: Palette(surface: RGB(0xDCDCFF), deep: RGB(0x6B6EE6), shade: RGB(0x3C3EA6))
        case .deepSeek: Palette(surface: RGB(0xCDD3DE), deep: RGB(0x5B606B), shade: RGB(0x33363E))
        }
    }

    static let warning = Palette(surface: RGB(0xFFD98A), deep: RGB(0xEC9A06), shade: RGB(0x8A4A00))
    static let danger = Palette(surface: RGB(0xFF6F6A), deep: RGB(0xC8151B), shade: RGB(0x8A0F14))

    static func forLevel(_ level: UsageLevel, app: TargetApp) -> Palette {
        switch level {
        case .normal: .app(app)
        case .warning: .warning
        case .danger: .danger
        }
    }

    func approaching(_ target: Palette, by k: Double) -> Palette {
        Palette(surface: surface.approaching(target.surface, by: k),
                deep: deep.approaching(target.deep, by: k),
                shade: shade.approaching(target.shade, by: k))
    }

    func isClose(to other: Palette) -> Bool {
        surface.isClose(to: other.surface) && deep.isClose(to: other.deep) && shade.isClose(to: other.shade)
    }
}

/// Opacities that rise in warning and danger so the water reads on icons of a
/// similar hue and white text stays legible on warm shades. Index by emphasis
/// 0 (normal) … 1 (warning/danger).
nonisolated enum Emphasis {
    static let tint = (0.3, 0.5)
    static let label = (0.75, 0.85)
    static let bar = (0.5, 0.65)

    static func value(_ range: (Double, Double), _ t: Double) -> Double { range.0 + (range.1 - range.0) * t }
}
