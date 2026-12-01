import AppKit
import CoreText

/// An app icon rasterized at one pixel size, with the mask and bounds of its
/// body (the icon shape without the drop shadow).
nonisolated final class IconArtwork: @unchecked Sendable {
    let image: CGImage
    /// White with the body's coverage as alpha, for `destinationIn`.
    let mask: CGImage
    /// Body bounds in pixels, bottom-left origin.
    let body: CGRect
    let pixels: Int
    /// Reused for every frame at this size; rendering happens on the main
    /// thread only.
    let mainBuffer: CGContext
    /// The body coverage as a grayscale image, for clipping.
    let clipMask: CGImage
    let underBuffer: CGContext
    let labelBuffer: CGContext

    struct UnderwaterKey: Equatable { var level: CGFloat; var palette: Palette; var emphasis: Double }
    var underwater: (key: UnderwaterKey, image: CGImage)?

    struct LabelsKey: Equatable {
        var label: String?, countdown: String?, barAlpha: Double, palette: Palette, emphasis: Double
        var labelSize: Double, countdownFont: Double, countdownBar: Double
    }
    var labels: (key: LabelsKey, image: CGImage)?

    /// `fillingBody` scales the icon so its body spans the whole canvas and
    /// leaves out the shadow, for drawing over a body the Dock has already
    /// drawn; otherwise the whole icon fits the canvas.
    init?(icon: NSImage, pixels: Int, fillingBody: Bool, cachedUnitBody: CGRect? = nil) {
        guard pixels > 0, let context = Self.context(pixels) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        var iconRect = rect
        if fillingBody {
            guard let unit = cachedUnitBody ?? Self.unitBody(of: icon) else { return nil }
            let size = CGFloat(pixels)
            iconRect = CGRect(x: -unit.minX / unit.width * size, y: -unit.minY / unit.height * size,
                              width: size / unit.width, height: size / unit.height)
        }
        Self.draw(icon, in: iconRect, into: context)
        guard var image = context.makeImage(), let data = context.data else { return nil }

        // The shadow stays under 10% opaque. The body's anti-aliased edge
        // counts fully from half coverage on: the Dock's own icon edge lies
        // underneath, so the bars have to cover it to the last pixel.
        let bytes = data.bindMemory(to: UInt8.self, capacity: pixels * pixels * 4)
        let rowBytes = context.bytesPerRow
        guard let maskContext = Self.context(pixels), let maskData = maskContext.data else { return nil }
        let out = maskData.bindMemory(to: UInt8.self, capacity: pixels * pixels * 4)
        var minX = pixels, minY = pixels, maxX = -1, maxY = -1
        for row in 0..<pixels {
            for column in 0..<pixels {
                let i = row * rowBytes + column * 4
                let alpha = Double(bytes[i + 3]) / 255
                let t = min(max((alpha - 0.1) / 0.4, 0), 1)
                let m = UInt8((t * t * (3 - 2 * t) * 255).rounded())
                let o = row * maskContext.bytesPerRow + column * 4
                out[o] = m; out[o + 1] = m; out[o + 2] = m; out[o + 3] = m
                if m > 127 {
                    minX = min(minX, column); maxX = max(maxX, column)
                    minY = min(minY, row); maxY = max(maxY, row)
                }
            }
        }
        guard maxX >= minX, let mask = maskContext.makeImage(),
              let main = Self.context(pixels), let under = Self.context(pixels), let labels = Self.context(pixels),
              let gray = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        gray.draw(mask, in: rect)
        guard let clipMask = gray.makeImage() else { return nil }
        if fillingBody {
            context.clear(rect)
            context.saveGState()
            context.clip(to: rect, mask: clipMask)
            context.draw(image, in: rect)
            context.restoreGState()
            guard let body = context.makeImage() else { return nil }
            image = body
        }
        self.clipMask = clipMask
        labelBuffer = labels
        mainBuffer = main
        underBuffer = under
        self.image = image
        self.mask = mask
        self.pixels = pixels
        // Rows in memory run top to bottom; flip to the bottom-left origin.
        body = CGRect(x: minX, y: pixels - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private static func draw(_ icon: NSImage, in rect: CGRect, into context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        icon.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The body's bounds as a fraction of the icon, bottom-left origin, read
    /// from a large rendering so the fraction is accurate to a fifth of a
    /// pixel at Dock sizes.
    static func unitBody(of icon: NSImage) -> CGRect? {
        let probe = 512
        guard let context = context(probe), let data = context.data else { return nil }
        draw(icon, in: CGRect(x: 0, y: 0, width: probe, height: probe), into: context)
        let bytes = data.bindMemory(to: UInt8.self, capacity: probe * probe * 4)
        var minX = probe, minY = probe, maxX = -1, maxY = -1
        for row in 0..<probe {
            for column in 0..<probe where bytes[row * context.bytesPerRow + column * 4 + 3] > 127 {
                minX = min(minX, column); maxX = max(maxX, column)
                minY = min(minY, row); maxY = max(maxY, row)
            }
        }
        guard maxX >= minX else { return nil }
        let size = CGFloat(probe)
        return CGRect(x: CGFloat(minX) / size, y: CGFloat(probe - 1 - maxY) / size,
                      width: CGFloat(maxX - minX + 1) / size, height: CGFloat(maxY - minY + 1) / size)
    }

    static func context(_ pixels: Int) -> CGContext? {
        CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

/// Everything one rendered frame depends on.
nonisolated struct IconFrame: Sendable {
    var fill: Double            // water height, 0...1 of the body
    var palette: Palette
    var emphasis: Double        // 0 normal … 1 warning/danger
    var barAlpha: Double        // countdown bar fade
    var amplitude: Double       // water motion, 0 = flat
    var phase: Double
    var showWater: Bool
    var label: String?          // nil hides the percentage
    var countdown: String?
    var labelSize: Double       // font size, fraction of the body edge
    var countdownFont: Double
    var countdownBar: Double
}

/// Draws a Dock icon with its usage overlay (docs/design/overlay.md「图标元素」).
/// Coordinates are pixels with a bottom-left origin.
nonisolated enum IconRenderer {
    static func render(_ frame: IconFrame, artwork art: IconArtwork, scale: CGFloat) -> CGImage? {
        let pixels = art.pixels
        let size = CGFloat(pixels)
        let full = CGRect(x: 0, y: 0, width: size, height: size)
        let context = art.mainBuffer
        context.clear(full)
        context.draw(art.image, in: full)
        // Everything else stays inside the icon body.
        context.saveGState()
        context.clip(to: full, mask: art.clipMask)
        let overlay = context

        if frame.showWater, frame.fill > 0.001 {
            drawWater(frame, art: art, into: overlay, scale: scale)
        }
        if frame.barAlpha > 0.001 && frame.countdown != nil || frame.label != nil {
            overlay.draw(labels(frame, art: art), in: full)
        }

        context.restoreGState()
        return context.makeImage()
    }

    // MARK: - Water

    private static func drawWater(_ frame: IconFrame, art: IconArtwork, into overlay: CGContext, scale: CGFloat) {
        let size = CGFloat(art.pixels)
        let full = CGRect(x: 0, y: 0, width: size, height: size)
        let body = art.body, edge = body.width
        let filled = frame.fill >= 0.999
        let level: CGFloat = filled ? body.maxY + edge * 0.06 : body.minY + CGFloat(frame.fill) * edge
        let a = frame.amplitude, t = frame.phase

        func surface(_ x: CGFloat) -> CGFloat {
            guard a > 0 else { return level }
            let u = Double(x / size)
            return level + CGFloat(a) * edge * CGFloat(0.009 * sin(u * 7.2 + t * 2.1) + 0.005 * sin(u * 15.5 - t * 3.3))
                + CGFloat(a) * (x - size / 2) * CGFloat(0.035 * sin(t * 1.15))
        }
        let step = max(2, (size / 64).rounded())
        let points = stride(from: body.minX - step, through: body.maxX + step, by: step).map { CGPoint(x: $0, y: surface($0)) }

        let underImage = underwater(art: art, level: level, palette: frame.palette, emphasis: frame.emphasis)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!

        let water = CGMutablePath()
        water.move(to: CGPoint(x: points[0].x, y: 0))
        points.forEach { water.addLine(to: $0) }
        water.addLine(to: CGPoint(x: points[points.count - 1].x, y: 0))
        water.closeSubpath()

        overlay.saveGState()
        overlay.addPath(water)
        overlay.clip()
        overlay.draw(underImage, in: full)
        // A light band just under the surface.
        let band = CGGradient(colorsSpace: space,
                              colors: [CGColor(gray: 1, alpha: 0.28), CGColor(gray: 1, alpha: 0)] as CFArray,
                              locations: [0, 1])!
        overlay.drawLinearGradient(band, start: CGPoint(x: 0, y: level), end: CGPoint(x: 0, y: level - edge * 0.07), options: [])
        overlay.restoreGState()

        guard !filled else { return }
        overlay.saveGState()
        let line = CGMutablePath()
        line.addLines(between: points)
        overlay.addPath(line)
        // A soft halo under a crisp line; two strokes cost far less than a blur.
        let width = max(scale * 0.9, edge * 0.0075)
        overlay.setLineJoin(.round)
        overlay.setLineWidth(width * 3)
        overlay.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
        overlay.strokePath()
        overlay.addPath(line)
        overlay.setLineWidth(width)
        overlay.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        overlay.strokePath()
        overlay.restoreGState()
    }

    /// The countdown bar and the percentage label. They change far less
    /// often than the water moves, so they are drawn once per change.
    private static func labels(_ frame: IconFrame, art: IconArtwork) -> CGImage {
        let key = IconArtwork.LabelsKey(label: frame.label, countdown: frame.countdown,
                                        barAlpha: (frame.barAlpha * 100).rounded() / 100, palette: frame.palette,
                                        emphasis: (frame.emphasis * 100).rounded() / 100, labelSize: frame.labelSize,
                                        countdownFont: frame.countdownFont, countdownBar: frame.countdownBar)
        if let cached = art.labels, cached.key == key { return cached.image }
        let size = CGFloat(art.pixels)
        let labels = art.labelBuffer
        labels.clear(CGRect(x: 0, y: 0, width: size, height: size))
        let body = art.body
        let edge = body.width
        if frame.barAlpha > 0.001, let countdown = frame.countdown {
            let barHeight = edge * frame.countdownBar
            labels.saveGState()
            labels.setFillColor(frame.palette.shade.cgColor(alpha: Emphasis.value(Emphasis.bar, frame.emphasis) * frame.barAlpha))
            labels.fill(CGRect(x: body.minX - 2, y: body.maxY - barHeight, width: edge + 4, height: barHeight + 2))
            let font = roundedFont(size: edge * frame.countdownFont)
            let line = textLine(countdown, font: font, alpha: frame.barAlpha)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let baseline = body.maxY - barHeight / 2 - CTFontGetCapHeight(font) / 2 - edge * 0.008
            drawText(line, at: CGPoint(x: body.midX - width / 2, y: baseline), in: labels, edge: edge)
            labels.restoreGState()
        }
        if let label = frame.label {
            let fontSize = edge * frame.labelSize
            let font = roundedFont(size: fontSize)
            let line = textLine(label, font: font, alpha: 1)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let cap = CTFontGetCapHeight(font)
            let padLeft = edge * 0.06 + fontSize * 0.45, padRight = fontSize * 0.3
            let padTop = fontSize * 0.28, padBottom = edge * 0.035 + fontSize * 0.2
            let baseline = body.minY + padBottom
            let x0 = body.minX - 2, x1 = body.minX + padLeft + width + padRight
            let y0 = body.minY - 2, y1 = baseline + cap + padTop
            let radius = (y1 - y0) * 0.16
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x0, y: y0))
            path.addLine(to: CGPoint(x: x0, y: y1))
            path.addLine(to: CGPoint(x: x1 - radius, y: y1))
            path.addArc(tangent1End: CGPoint(x: x1, y: y1), tangent2End: CGPoint(x: x1, y: y1 - radius), radius: radius)
            path.addLine(to: CGPoint(x: x1, y: y0))
            path.closeSubpath()
            labels.addPath(path)
            labels.setFillColor(frame.palette.shade.cgColor(alpha: Emphasis.value(Emphasis.label, frame.emphasis)))
            labels.fillPath()
            drawText(line, at: CGPoint(x: body.minX + padLeft, y: baseline), in: labels, edge: edge)
        }

        let image = labels.makeImage()!
        art.labels = (key, image)
        return image
    }

    /// The icon below the surface: shifted a little down and right like
    /// refraction, then tinted with the water. It depends only on the level
    /// and the colors, not on the waves, so it is drawn once and reused while
    /// the surface moves.
    private static func underwater(art: IconArtwork, level: CGFloat, palette: Palette, emphasis: Double) -> CGImage {
        let key = IconArtwork.UnderwaterKey(level: (level * 2).rounded() / 2, palette: palette,
                                            emphasis: (emphasis * 100).rounded() / 100)
        if let cached = art.underwater, cached.key == key { return cached.image }

        let size = CGFloat(art.pixels)
        let full = CGRect(x: 0, y: 0, width: size, height: size)
        let body = art.body, edge = body.width
        let under = art.underBuffer
        under.setBlendMode(.normal)
        under.setAlpha(1)
        under.clear(full)
        // The unshifted icon fills the gap the shift leaves at the edge.
        under.draw(art.image, in: full)
        under.draw(art.image, in: full.offsetBy(dx: edge * 0.012, dy: -edge * 0.022))
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  colors: [palette.surface.cgColor(), palette.deep.cgColor()] as CFArray,
                                  locations: [0, 1])!
        under.saveGState()
        under.clip(to: body.insetBy(dx: -2, dy: -2))
        under.setBlendMode(.multiply)
        under.drawLinearGradient(gradient, start: CGPoint(x: 0, y: key.level), end: CGPoint(x: 0, y: body.minY),
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        under.setBlendMode(.sourceAtop)
        under.setAlpha(Emphasis.value(Emphasis.tint, emphasis))
        under.drawLinearGradient(gradient, start: CGPoint(x: 0, y: key.level), end: CGPoint(x: 0, y: body.minY),
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        under.restoreGState()
        let image = under.makeImage()!
        art.underwater = (key, image)
        return image
    }

    // MARK: - Text

    nonisolated(unsafe) private static var fonts: [CGFloat: CTFont] = [:]

    static func roundedFont(size: CGFloat) -> CTFont {
        let key = (size * 10).rounded() / 10
        if let font = fonts[key] { return font }
        let system = NSFont.systemFont(ofSize: key, weight: .bold)
        let rounded = system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: key) }
        let font = (rounded ?? system) as CTFont
        fonts[key] = font
        return font
    }

    private static func textLine(_ string: String, font: CTFont, alpha: Double) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: CGColor(gray: 1, alpha: alpha),
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    /// White text with a faint shadow so it stays legible on light shades.
    private static func drawText(_ line: CTLine, at point: CGPoint, in context: CGContext, edge: CGFloat) {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -edge * 0.004), blur: edge * 0.014,
                          color: CGColor(gray: 0, alpha: 0.28))
        context.textPosition = point
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
