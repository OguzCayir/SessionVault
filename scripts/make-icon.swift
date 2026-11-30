// Draws the app icon. Run: swift scripts/make-icon.swift && iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
import AppKit

let dir = "build/AppIcon.iconset"
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (size, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"), (256, "128x128@2x"),
                     (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(size) / 1024
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(red: r, green: g, blue: b, alpha: 1) }
    func circle(_ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: (512 - r) * s, y: (545 - r) * s, width: 2 * r * s, height: 2 * r * s))
    }
    NSGradient(starting: color(0.16, 0.14, 0.34), ending: color(0.33, 0.24, 0.62))!
        .draw(in: NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s),
                               xRadius: 185 * s, yRadius: 185 * s), angle: 60)
    // a chat bubble whose middle is the dial of a safe
    color(0.97, 0.95, 0.91).setFill()
    let bubble = NSBezierPath(roundedRect: NSRect(x: 232 * s, y: 315 * s, width: 560 * s, height: 460 * s),
                              xRadius: 120 * s, yRadius: 120 * s)
    bubble.fill()
    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: 330 * s, y: 360 * s))
    tail.line(to: NSPoint(x: 315 * s, y: 215 * s))
    tail.line(to: NSPoint(x: 480 * s, y: 330 * s))
    tail.close()
    tail.fill()
    color(0.20, 0.17, 0.42).setFill()
    circle(162).fill()
    color(0.96, 0.69, 0.27).setStroke()
    for i in 0..<4 {
        let a = CGFloat(i) * .pi / 2 + .pi / 4, p = NSBezierPath()
        p.move(to: NSPoint(x: (512 + 40 * cos(a)) * s, y: (545 + 40 * sin(a)) * s))
        p.line(to: NSPoint(x: (512 + 112 * cos(a)) * s, y: (545 + 112 * sin(a)) * s))
        p.lineWidth = 34 * s
        p.lineCapStyle = .round
        p.stroke()
    }
    color(0.96, 0.69, 0.27).setFill()
    circle(58).fill()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
