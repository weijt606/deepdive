// Draws the DeepDive app icon and writes assets/AppIcon.icns (plus a 1024 px PNG).
// Run from the repository root:  swift scripts/make-icon.swift
// The design: a pointer diving into deep water, in blue-green: cyan sky over deep blue water.
import AppKit

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func draw(_ ctx: CGContext) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    // macOS icon grid: an 824 pt rounded square centred on 1024, with room for the shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(color(0x0c2a4a)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()

    // Sky to deep water: teal at the top, navy at the bottom.
    let bg = CGGradient(colorsSpace: space,
                        colors: [color(0x2bc4d8), color(0x0e7fa8), color(0x0c2a4a)] as CFArray,
                        locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Water surface and two deeper bands.
    let surface: CGFloat = 470
    func wave(_ y: CGFloat, _ amp: CGFloat, _ fill: CGColor) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 80, y: y))
        p.addCurve(to: CGPoint(x: 512, y: y), control1: CGPoint(x: 230, y: y + amp), control2: CGPoint(x: 360, y: y - amp))
        p.addCurve(to: CGPoint(x: 944, y: y), control1: CGPoint(x: 664, y: y + amp), control2: CGPoint(x: 794, y: y - amp))
        p.addLine(to: CGPoint(x: 944, y: 80)); p.addLine(to: CGPoint(x: 80, y: 80)); p.closeSubpath()
        ctx.addPath(p); ctx.setFillColor(fill); ctx.fillPath()
    }
    wave(surface, 34, color(0x14b8a6, 0.55))
    wave(surface - 120, 28, color(0x0e6f9c, 0.8))
    wave(surface - 240, 22, color(0x0b2545, 0.9))

    // Ripples where the pointer enters the water.
    ctx.setLineCap(.round)
    for (i, r) in [CGFloat(70), 130, 190].enumerated() {
        ctx.setStrokeColor(color(0xa5f3fc, 0.75 - CGFloat(i) * 0.22))
        ctx.setLineWidth(14 - CGFloat(i) * 3)
        ctx.addEllipse(in: CGRect(x: 510 - r, y: surface - r * 0.28, width: r * 2, height: r * 0.56))
        ctx.strokePath()
    }

    // The pointer, tip down, half under water.
    let pointer = CGMutablePath()
    let pts: [CGPoint] = [
        CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 330), CGPoint(x: 78, y: 252),
        CGPoint(x: 128, y: 366), CGPoint(x: 176, y: 345), CGPoint(x: 126, y: 232),
        CGPoint(x: 236, y: 232),
    ]
    pointer.addLines(between: pts); pointer.closeSubpath()
    // The usual pointer outline, drawn in y-up space: the tip ends up at the bottom, diving in.
    var t = CGAffineTransform(translationX: 430, y: 300).scaledBy(x: 1.15, y: 1.15)
    let diving = pointer.copy(using: &t)!

    // Above the surface: white. Below: tinted, as if seen through water.
    ctx.saveGState()
    ctx.clip(to: CGRect(x: 0, y: surface, width: canvas, height: canvas))
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: color(0x000000, 0.35))
    ctx.addPath(diving); ctx.setFillColor(color(0xf0fdfa)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.clip(to: CGRect(x: 0, y: 0, width: canvas, height: surface))
    ctx.addPath(diving); ctx.setFillColor(color(0x67e8f9, 0.5)); ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(diving)
    ctx.setStrokeColor(color(0x082f49, 0.9)); ctx.setLineWidth(16); ctx.setLineJoin(.round)
    ctx.strokePath()

    // A few bubbles rising from the tip.
    for (x, y, r) in [(CGFloat(384), CGFloat(326), CGFloat(9)), (358, 370, 13), (376, 418, 17)] {
        ctx.setStrokeColor(color(0xcffafe, 0.7)); ctx.setLineWidth(5)
        ctx.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)); ctx.strokePath()
    }

    // Soft highlight along the top edge of the tile.
    let shine = CGGradient(colorsSpace: space,
                           colors: [color(0xffffff, 0.14), color(0xffffff, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(shine, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 700), options: [])
    ctx.restoreGState()
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    draw(ctx)
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try fm.createDirectory(atPath: "assets", withIntermediateDirectories: true)
try png(size: 1024).write(to: URL(fileURLWithPath: "assets/AppIcon.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "assets/AppIcon.icns"]
try iconutil.run(); iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote assets/AppIcon.icns and assets/AppIcon.png")
