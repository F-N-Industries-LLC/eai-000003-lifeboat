// Draws the Lifeboat mark (a ring buoy) with Core Graphics and writes every icon size the products need.
// Original artwork, drawn by this code. Usage: swift render-icon.swift <output directory>
//   app-1024.png            macOS/Windows app icon: the mark on a rounded blue tile
//   mark-{16,32,48,128,256,512}.png   the mark alone on transparency (extension toolbar, tray)
//   AppIcon.iconset/        ready for `iconutil -c icns`
import AppKit
import Foundation

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// Draws the ring buoy centred in a square of side `s` whose origin is the context origin.
func drawMark(_ cg: CGContext, side s: CGFloat, scale k: CGFloat) {
    let c = CGPoint(x: s / 2, y: s / 2)
    let outer = s * 0.5 * k
    let inner = outer * 0.47
    let space = CGColorSpaceCreateDeviceRGB()

    // Soft shadow under the ring.
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.05, color: rgb(0x000000, 0.35))
    let ring = CGMutablePath()
    ring.addEllipse(in: CGRect(x: c.x - outer, y: c.y - outer, width: outer * 2, height: outer * 2))
    ring.addEllipse(in: CGRect(x: c.x - inner, y: c.y - inner, width: inner * 2, height: inner * 2))
    cg.addPath(ring)
    cg.setFillColor(rgb(0xFFFFFF))
    cg.fillPath(using: .evenOdd)
    cg.restoreGState()

    // White body with a faint top-to-bottom shade.
    cg.saveGState()
    cg.addPath(ring)
    cg.clip(using: .evenOdd)
    let white = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF), rgb(0xE6ECF5)] as CFArray, locations: [0, 1])!
    cg.drawLinearGradient(white, start: CGPoint(x: c.x, y: c.y + outer), end: CGPoint(x: c.x, y: c.y - outer), options: [])

    // Four orange bands on the diagonals.
    let band = CGFloat.pi / 4.4
    for i in 0..<4 {
        let mid = CGFloat.pi / 4 + CGFloat(i) * CGFloat.pi / 2
        let wedge = CGMutablePath()
        wedge.move(to: c)
        wedge.addArc(center: c, radius: outer * 1.1, startAngle: mid - band / 2, endAngle: mid + band / 2, clockwise: false)
        wedge.closeSubpath()
        cg.saveGState()
        cg.addPath(wedge)
        cg.clip()
        let orange = CGGradient(colorsSpace: space, colors: [rgb(0xFF8A3D), rgb(0xF2542D)] as CFArray, locations: [0, 1])!
        cg.drawLinearGradient(orange, start: CGPoint(x: c.x, y: c.y + outer), end: CGPoint(x: c.x, y: c.y - outer), options: [])
        cg.restoreGState()
    }

    // Rounded-tube shading: darker towards both edges of the ring.
    let tube = CGGradient(colorsSpace: space,
                          colors: [rgb(0x0A1433, 0.22), rgb(0x0A1433, 0), rgb(0xFFFFFF, 0.10), rgb(0x0A1433, 0), rgb(0x0A1433, 0.26)] as CFArray,
                          locations: [0, 0.22, 0.5, 0.78, 1])!
    cg.drawRadialGradient(tube, startCenter: c, startRadius: inner, endCenter: c, endRadius: outer, options: [])
    cg.restoreGState()
}

func bitmap(_ side: Int, _ draw: (CGContext, CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    context.cgContext.interpolationQuality = .high
    draw(context.cgContext, CGFloat(side))
    context.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

func appIcon(_ side: Int) -> Data {
    bitmap(side) { cg, s in
        // The macOS icon grid: an 824-point tile inside a 1024-point canvas.
        let inset = s * 100 / 1024
        let tile = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        let path = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.2237, cornerHeight: tile.width * 0.2237, transform: nil)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.02, color: rgb(0x000000, 0.3))
        cg.addPath(path)
        cg.setFillColor(rgb(0x14235A))
        cg.fillPath()
        cg.restoreGState()
        cg.saveGState()
        cg.addPath(path)
        cg.clip()
        let space = CGColorSpaceCreateDeviceRGB()
        let sea = CGGradient(colorsSpace: space, colors: [rgb(0x3B7BFF), rgb(0x1B3FB8), rgb(0x0C1B52)] as CFArray, locations: [0, 0.55, 1])!
        cg.drawLinearGradient(sea, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
        // Two quiet wave lines behind the ring.
        cg.setLineCap(.round)
        for (row, alpha) in [(0.30, 0.16), (0.21, 0.10)] {
            let y = tile.minY + tile.height * CGFloat(row)
            let wave = CGMutablePath()
            let step = tile.width / 4
            wave.move(to: CGPoint(x: tile.minX - step, y: y))
            var x = tile.minX - step
            var up = true
            while x < tile.maxX + step {
                wave.addQuadCurve(to: CGPoint(x: x + step, y: y), control: CGPoint(x: x + step / 2, y: y + (up ? 1 : -1) * tile.height * 0.045))
                x += step
                up.toggle()
            }
            cg.addPath(wave)
            cg.setStrokeColor(rgb(0xFFFFFF, CGFloat(alpha)))
            cg.setLineWidth(s * 0.02)
            cg.strokePath()
        }
        cg.restoreGState()
        drawMark(cg, side: s, scale: 0.56)
    }
}

func mark(_ side: Int) -> Data {
    bitmap(side) { cg, s in drawMark(cg, side: s, scale: 0.92) }
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = out.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try appIcon(1024).write(to: out.appendingPathComponent("app-1024.png"))
for side in [16, 32, 48, 128, 256, 512] { try mark(side).write(to: out.appendingPathComponent("mark-\(side).png")) }
for (name, side) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                     ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try appIcon(side).write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
print("icons written to \(out.path)")
