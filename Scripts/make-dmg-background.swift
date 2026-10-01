// Renders the DMG window background (1x and 2x) for the drag-to-install layout.
// Usage: swift Scripts/make-dmg-background.swift <output-directory>
// Layout must match Scripts/make-dmg.sh: 660×400 window, app at (170, 190), Applications at (490, 190).
import AppKit

let outputDirectory = CommandLine.arguments.dropFirst().first ?? "build"
let size = NSSize(width: 660, height: 400)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func draw() {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    // Finder's coordinates are top-left; flip so the layout numbers match create-dmg's.
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)

    // Soft, light base so Finder's dark icon labels stay readable.
    let base = NSGradient(colors: [color(0.985, 0.98, 1), color(0.94, 0.93, 0.99)])!
    base.draw(in: NSRect(origin: .zero, size: size), angle: 90)

    // Brand glows.
    for (x, y, r, c) in [
        (120.0, 60.0, 260.0, color(0.45, 0.55, 1, 0.20)),
        (560.0, 340.0, 280.0, color(1, 0.45, 0.7, 0.16)),
        (360.0, 200.0, 220.0, color(0.65, 0.45, 1, 0.12)),
    ] {
        let glow = NSGradient(colors: [c, c.withAlphaComponent(0)])!
        glow.draw(fromCenter: NSPoint(x: x, y: y), radius: 0, toCenter: NSPoint(x: x, y: y), radius: r, options: [])
    }

    // Wordmark.
    let title = NSAttributedString(string: "Faders", attributes: [
        .font: NSFont.systemFont(ofSize: 22, weight: .heavy),
        .foregroundColor: color(0.16, 0.13, 0.32),
    ])
    let subtitle = NSAttributedString(string: "Per-app volume for your Mac", attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: color(0.35, 0.33, 0.5),
    ])
    func drawCentered(_ text: NSAttributedString, y: CGFloat) {
        let bounds = text.size()
        ctx.saveGState()
        ctx.translateBy(x: 0, y: y + bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        text.draw(at: NSPoint(x: (size.width - bounds.width) / 2, y: 0))
        ctx.restoreGState()
    }
    drawCentered(title, y: 34)
    drawCentered(subtitle, y: 64)

    // Arrow from the app slot to Applications, in the brand gradient.
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 258, y: 182))
    arrow.curve(to: NSPoint(x: 398, y: 182), controlPoint1: NSPoint(x: 300, y: 150), controlPoint2: NSPoint(x: 356, y: 150))
    // Arrowhead: two 18pt barbs at ±30° from the curve's end tangent.
    let tip = NSPoint(x: 398, y: 182)
    let tangent = CGVector(dx: 398 - 356, dy: 182 - 150)
    let angle = atan2(tangent.dy, tangent.dx)
    let head = NSBezierPath()
    for (index, spread) in [CGFloat.pi / 6, -CGFloat.pi / 6].enumerated() {
        let barb = NSPoint(x: tip.x - 18 * cos(angle + spread), y: tip.y - 18 * sin(angle + spread))
        if index == 0 { head.move(to: barb); head.line(to: tip) } else { head.line(to: barb) }
    }

    ctx.saveGState()
    ctx.setLineWidth(5)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    for path in [arrow, head] {
        ctx.addPath(path.cgPath)
    }
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let gradient = NSGradient(colors: [color(0.38, 0.55, 1), color(0.7, 0.45, 1), color(1, 0.45, 0.7)])!
    gradient.draw(in: NSRect(x: 250, y: 130, width: 160, height: 80), angle: 0)
    ctx.restoreGState()

    // Instruction.
    let hint = NSAttributedString(string: "Drag Faders into Applications, then open it from your menu bar.", attributes: [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
        .foregroundColor: color(0.3, 0.28, 0.45),
    ])
    drawCentered(hint, y: 330)
}

func render(scale: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
try render(scale: 1).write(to: URL(fileURLWithPath: "\(outputDirectory)/dmg-background.png"))
try render(scale: 2).write(to: URL(fileURLWithPath: "\(outputDirectory)/dmg-background@2x.png"))
print("Wrote \(outputDirectory)/dmg-background{,@2x}.png")
