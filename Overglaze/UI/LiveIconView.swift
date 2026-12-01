import AppKit
import QuartzCore
import SwiftUI

/// The same renderer and animator as the Dock overlay, in a SwiftUI view, so
/// previews in Overglaze look exactly like the Dock. Hovering the preview
/// behaves like hovering the Dock tile. The parent rebuilds `target` from the
/// store's clock, so countdowns advance with the Dock's.
struct LiveIconView: NSViewRepresentable {
    var icon: NSImage?
    var size: CGFloat
    /// Builds the target for a hover state; nil shows the plain icon.
    var target: (_ hovering: Bool) -> IconTarget?

    func makeNSView(context: Context) -> LiveIconNSView { LiveIconNSView() }

    func updateNSView(_ view: LiveIconNSView, context: Context) {
        view.update(icon: icon, size: size, target: target)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveIconNSView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

final class LiveIconNSView: NSView {
    private let imageLayer = CALayer()
    private var icon: NSImage?
    private var size: CGFloat = 0
    private var makeTarget: (Bool) -> IconTarget? = { _ in nil }
    private var current: IconTarget?
    private var animator = IconAnimator()
    private var artwork: IconArtwork?
    private var hovering = false
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    func update(icon: NSImage?, size: CGFloat, target: @escaping (Bool) -> IconTarget?) {
        if self.icon !== icon || self.size != size { artwork = nil }
        self.icon = icon
        self.size = size
        makeTarget = target
        refresh()
    }

    override func layout() {
        super.layout()
        imageLayer.frame = bounds
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { link?.invalidate(); link = nil; return }
        artwork = nil
        refresh()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }

    private func refresh() {
        let target = makeTarget(hovering)
        guard target != current || artwork == nil else { return }
        current = target
        let result = target.map { animator.step(toward: $0, dt: 0) }
        draw()
        if result?.animating == true { startLink() }
    }

    private func draw() {
        guard let icon, let window else { return }
        let scale = window.backingScaleFactor
        let pixels = Int((size * scale).rounded())
        if artwork?.pixels != pixels { artwork = IconArtwork(icon: icon, pixels: pixels, fillingBody: false) }
        guard let artwork else { return }
        if let current {
            imageLayer.contents = IconRenderer.render(animator.frame(for: current), artwork: artwork, scale: scale)
        } else {
            imageLayer.contents = artwork.image
        }
    }

    private func startLink() {
        guard link == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        // The waves take seconds per cycle; 24 fps is smooth for them.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 24, preferred: 24)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastTick = 0
    }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = lastTick == 0 ? 1.0 / 60 : min(0.1, link.timestamp - lastTick)
        lastTick = link.timestamp
        guard let current else { link.invalidate(); self.link = nil; return }
        let result = animator.step(toward: current, dt: dt)
        if result.changed { draw() }
        if !result.animating {
            link.invalidate()
            self.link = nil
        }
    }
}
