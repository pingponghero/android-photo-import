// Draws the app icon and writes Resources/AppIcon.icns. Run: swift scripts/make-icon.swift
import AppKit

func symbol(_ name: String, size: CGFloat, color: NSColor, secondary: NSColor? = nil) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: [color, secondary ?? color]))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS icon grid: artwork inset ~10% with a squircle-ish corner radius.
    let tile = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGraphicsContext.current?.cgContext.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                                                   color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSColor.white.setFill(); tilePath.fill()
    NSGraphicsContext.current?.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
    NSGradient(colors: [NSColor(red: 0.20, green: 0.78, blue: 0.62, alpha: 1), NSColor(red: 0.13, green: 0.40, blue: 0.86, alpha: 1)])!
        .draw(in: tilePath, angle: -60)

    // Phone
    let pw = s * 0.30, ph = s * 0.52
    let phone = NSRect(x: s * 0.5 - pw / 2, y: s * 0.5 - ph / 2 - s * 0.01, width: pw, height: ph)
    let body = NSBezierPath(roundedRect: phone, xRadius: s * 0.045, yRadius: s * 0.045)
    NSColor.white.setFill(); body.fill()
    let screen = phone.insetBy(dx: s * 0.022, dy: s * 0.03)
    let screenPath = NSBezierPath(roundedRect: screen, xRadius: s * 0.025, yRadius: s * 0.025)
    NSColor(red: 0.10, green: 0.22, blue: 0.48, alpha: 1).setFill(); screenPath.fill()
    // arrow down into the Mac, drawn as a symbol on the screen
    if let arrow = symbol("arrow.down.circle.fill", size: s * 0.17, color: NSColor(red: 0.20, green: 0.78, blue: 0.62, alpha: 1), secondary: NSColor(red: 0.10, green: 0.22, blue: 0.48, alpha: 1)) {
        let r = NSRect(x: screen.midX - arrow.size.width / 2, y: screen.midY - arrow.size.height / 2 - s * 0.03,
                       width: arrow.size.width, height: arrow.size.height)
        arrow.draw(in: r)
    }
    if let photo = symbol("photo.fill", size: s * 0.085, color: NSColor.white.withAlphaComponent(0.85)) {
        photo.draw(at: NSPoint(x: screen.midX - photo.size.width / 2, y: screen.maxY - photo.size.height - s * 0.045),
                   from: .zero, operation: .sourceOver, fraction: 1)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let out = URL(fileURLWithPath: "Resources/AppIcon.icns")
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try p.run(); p.waitUntilExit()
try? render(512).write(to: fm.temporaryDirectory.appendingPathComponent("icon-preview.png"))
try? fm.removeItem(at: iconset)
print("wrote \(out.path) (status \(p.terminationStatus)); preview at \(fm.temporaryDirectory.path)/icon-preview.png")
