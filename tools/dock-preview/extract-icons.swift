// Renders installed apps' icons for the preview page. Live icons also get a
// mask of the icon body without its drop shadow; neighbors only give context.
// Usage: swift extract-icons.swift <output-dir>
import AppKit

let liveApps = [
    "chatgpt": "/Applications/ChatGPT.app",
    "claude": "/Applications/Claude.app",
    "antigravity": "/Applications/Antigravity.app",
]
let neighbors = [
    "finder": "/System/Library/CoreServices/Finder.app",
    "safari": "/System/Cryptexes/App/System/Applications/Safari.app",
    "settings": "/System/Applications/System Settings.app",
]
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let side = 1024

func render(_ path: String) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let icon = NSWorkspace.shared.icon(forFile: path)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func write(_ rep: NSBitmapImageRep, _ name: String) throws {
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}

for (name, path) in neighbors {
    try write(render(path), "\(name).png")
}

for (name, path) in liveApps {
    let icon = render(path)
    try write(icon, "\(name).png")

    // Body mask: the shadow never reaches high alpha, the body is opaque.
    let mask = icon.copy() as! NSBitmapImageRep
    let p = mask.bitmapData!
    for i in stride(from: 0, to: side * side * 4, by: 4) {
        let a = Double(p[i + 3]) / 255
        let t = min(max((a - 0.7) / 0.28, 0), 1)
        let m = UInt8((t * t * (3 - 2 * t) * 255).rounded())
        p[i] = m; p[i + 1] = m; p[i + 2] = m; p[i + 3] = m
    }
    try write(mask, "\(name)-mask.png")
}
