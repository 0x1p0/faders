// Renders Faders' app icon into an .icns file.
// Usage: swift Scripts/make-icon.swift <output.icns>
import AppKit

let output = CommandLine.arguments.dropFirst().first ?? "Resources/AppIcon.icns"

func render(size: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        let s = size / 1024
        ctx.scaleBy(x: s, y: s)

        // macOS icon grid: 824pt squircle centered on a 1024 canvas.
        let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

        // Drop shadow.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.addPath(shape)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Background gradient.
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let background = CGGradient(colorsSpace: space, colors: [
            CGColor(colorSpace: space, components: [0.10, 0.09, 0.22, 1])!,
            CGColor(colorSpace: space, components: [0.20, 0.13, 0.42, 1])!,
            CGColor(colorSpace: space, components: [0.36, 0.16, 0.52, 1])!,
        ] as CFArray, locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(background, start: CGPoint(x: 200, y: 100), end: CGPoint(x: 824, y: 924), options: [])

        // Soft top glow.
        let glow = CGGradient(colorsSpace: space, colors: [
            CGColor(colorSpace: space, components: [1, 1, 1, 0.16])!,
            CGColor(colorSpace: space, components: [1, 1, 1, 0])!,
        ] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 980), startRadius: 0, endCenter: CGPoint(x: 512, y: 980), endRadius: 620, options: [])

        // Three faders.
        let accent = CGGradient(colorsSpace: space, colors: [
            CGColor(colorSpace: space, components: [0.25, 0.62, 1.0, 1])!,
            CGColor(colorSpace: space, components: [0.62, 0.45, 1.0, 1])!,
            CGColor(colorSpace: space, components: [1.0, 0.45, 0.62, 1])!,
        ] as CFArray, locations: [0, 0.6, 1])!

        let columns: [CGFloat] = [352, 512, 672]
        let levels: [CGFloat] = [0.58, 0.82, 0.38]
        let bottom: CGFloat = 250, top: CGFloat = 774, trackWidth: CGFloat = 34

        for (x, level) in zip(columns, levels) {
            let track = CGRect(x: x - trackWidth / 2, y: bottom, width: trackWidth, height: top - bottom)
            ctx.addPath(CGPath(roundedRect: track, cornerWidth: trackWidth / 2, cornerHeight: trackWidth / 2, transform: nil))
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.13).cgColor)
            ctx.fillPath()

            let knobY = bottom + (top - bottom) * level
            let fill = CGRect(x: track.minX, y: bottom, width: trackWidth, height: knobY - bottom)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: fill, cornerWidth: trackWidth / 2, cornerHeight: trackWidth / 2, transform: nil))
            ctx.clip()
            ctx.drawLinearGradient(accent, start: CGPoint(x: x, y: bottom), end: CGPoint(x: x, y: top), options: [])
            ctx.restoreGState()

            let knob = CGRect(x: x - 62, y: knobY - 30, width: 124, height: 60)
            let knobPath = CGPath(roundedRect: knob, cornerWidth: 30, cornerHeight: 30, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.addPath(knobPath)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            let grip = CGRect(x: x - 30, y: knobY - 3, width: 60, height: 6)
            ctx.addPath(CGPath(roundedRect: grip, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.setFillColor(NSColor(calibratedWhite: 0.78, alpha: 1).cgColor)
            ctx.fillPath()
        }

        // Hairline edge.
        ctx.addPath(shape)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(3)
        ctx.strokePath()
        ctx.restoreGState()
        return true
    }
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Faders-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = CGFloat(base * scale)
        let image = render(size: pixels)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels), pixelsHigh: Int(pixels), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output]
try task.run()
task.waitUntilExit()
try? fm.removeItem(at: iconset)
guard task.terminationStatus == 0 else { exit(1) }
print("Wrote \(output)")
