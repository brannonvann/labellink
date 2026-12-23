// Draws packaging/AppIcon.icns. Run from the repository: swift packaging/icon.swift
import AppKit

let set = FileManager.default.temporaryDirectory.appendingPathComponent("labellink-\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.16, green: 0.38, blue: 0.93, alpha: 1), ending: NSColor(red: 0.36, green: 0.68, blue: 1, alpha: 1))!.draw(in: tile, angle: 90)
    tile.addClip()
    // The label coming out of the printer's slot.
    NSColor(white: 0.13, alpha: 1).setFill(); NSRect(x: 100, y: 100, width: 190, height: 824).fill()
    let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.35); shadow.shadowBlurRadius = 30; shadow.shadowOffset = NSSize(width: 0, height: -10)
    NSGraphicsContext.saveGraphicsState(); shadow.set()
    NSColor.white.setFill(); NSRect(x: 290, y: 352, width: 520, height: 320).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor.black.setFill(); NSRect(x: 268, y: 312, width: 30, height: 400).fill()
    let text = NSAttributedString(string: "Aa", attributes: [.font: NSFont.systemFont(ofSize: 270, weight: .bold), .foregroundColor: NSColor.black])
    let s = text.size(); text.draw(at: NSPoint(x: 550 - s.width / 2, y: 512 - s.height / 2))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "packaging/AppIcon.icns"]
try! p.run(); p.waitUntilExit(); exit(p.terminationStatus)
