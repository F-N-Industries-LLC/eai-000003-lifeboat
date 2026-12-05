// Composes marketing images from REAL captures of the app.
//
// Every pixel of the product in the output comes from a PNG that the app (or the extension running in
// a real browser) rendered itself. This tool only adds what is around it: a generated gradient backdrop,
// a drop shadow, rounded window corners and typeset caption text. Nothing is drawn by an image model.
//
// Usage:
//   swift compose.swift <spec.json> <output.png>
//
// spec.json:
// {
//   "width": 2400, "height": 1500,
//   "background": { "colors": ["#0B1026", "#1B2A5C", "#3A1C5C"], "angle": 35, "glow": "#5B8CFF" },
//   "headline": "Your sidebar, in the browser you already use",      (optional)
//   "subhead": "Spaces, pinned tabs and folders for Chrome and Safari", (optional)
//   "textColor": "#FFFFFF",
//   "layers": [
//     { "image": "captures/sidebar.png", "x": 0.5, "y": 0.58, "height": 0.72, "cornerRadius": 22, "shadow": true }
//   ]
// }
// Layer x and y are the centre of the image as a fraction of the canvas (y measured from the top);
// give "height" or "width" as a fraction of the canvas and the other side follows the image's shape.
import AppKit
import Foundation

struct Spec: Decodable {
    struct Background: Decodable { var colors: [String]; var angle: Double?; var glow: String? }
    struct Layer: Decodable {
        var image: String; var x: Double; var y: Double
        var width: Double?; var height: Double?
        var cornerRadius: Double?; var shadow: Bool?
    }
    var width: Int; var height: Int
    var background: Background
    var headline: String?; var subhead: String?; var textColor: String?
    var headlineSize: Double?; var textY: Double?
    var layers: [Layer]
}

func color(_ hex: String, alpha: CGFloat = 1) -> NSColor {
    var value: UInt64 = 0
    Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
    return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                   blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: swift compose.swift <spec.json> <output.png>\n".utf8))
    exit(2)
}
let specURL = URL(fileURLWithPath: arguments[1])
let spec = try JSONDecoder().decode(Spec.self, from: Data(contentsOf: specURL))
let base = specURL.deletingLastPathComponent()
let W = CGFloat(spec.width), H = CGFloat(spec.height)

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: spec.width, pixelsHigh: spec.height,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("no canvas") }
NSGraphicsContext.current = context
let cg = context.cgContext

// Backdrop: a linear gradient, then one soft radial glow.
let canvas = NSRect(x: 0, y: 0, width: W, height: H)
NSGradient(colors: spec.background.colors.map { color($0) })?.draw(in: canvas, angle: CGFloat(spec.background.angle ?? 35))
if let glow = spec.background.glow {
    let colors = [color(glow, alpha: 0.55).cgColor, color(glow, alpha: 0).cgColor] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
        cg.drawRadialGradient(gradient, startCenter: CGPoint(x: W * 0.72, y: H * 0.35), startRadius: 0,
                              endCenter: CGPoint(x: W * 0.72, y: H * 0.35), endRadius: max(W, H) * 0.6, options: [])
    }
}

// Caption text.
let textColor = color(spec.textColor ?? "#FFFFFF")
var textTop = H * (1 - CGFloat(spec.textY ?? 0.07))
func drawCentered(_ string: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: textColor.withAlphaComponent(alpha),
        .paragraphStyle: paragraph,
        .kern: -size * 0.015,
    ]
    let text = NSAttributedString(string: string, attributes: attributes)
    let bounds = text.boundingRect(with: NSSize(width: W * 0.86, height: H), options: [.usesLineFragmentOrigin])
    text.draw(with: NSRect(x: W * 0.07, y: textTop - bounds.height, width: W * 0.86, height: bounds.height),
              options: [.usesLineFragmentOrigin])
    textTop -= bounds.height + size * 0.35
}
if let headline = spec.headline {
    drawCentered(headline, size: CGFloat(spec.headlineSize ?? Double(H) * 0.058), weight: .bold, alpha: 1)
}
if let subhead = spec.subhead {
    drawCentered(subhead, size: CGFloat(spec.headlineSize ?? Double(H) * 0.058) * 0.5, weight: .regular, alpha: 0.82)
}

// The real captures.
for layer in spec.layers {
    let url = URL(fileURLWithPath: layer.image, relativeTo: base)
    guard let image = NSImage(contentsOf: url), let source = image.representations.first else {
        FileHandle.standardError.write(Data("missing capture: \(url.path)\n".utf8))
        exit(1)
    }
    let aspect = CGFloat(source.pixelsWide) / CGFloat(max(source.pixelsHigh, 1))
    var size: NSSize
    if let h = layer.height { size = NSSize(width: H * CGFloat(h) * aspect, height: H * CGFloat(h)) }
    else { let w = W * CGFloat(layer.width ?? 0.5); size = NSSize(width: w, height: w / aspect) }
    let rect = NSRect(x: W * CGFloat(layer.x) - size.width / 2, y: H * (1 - CGFloat(layer.y)) - size.height / 2,
                      width: size.width, height: size.height)
    let radius = CGFloat(layer.cornerRadius ?? 0)
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    if layer.shadow ?? true {
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -H * 0.012), blur: H * 0.045,
                     color: NSColor.black.withAlphaComponent(0.55).cgColor)
        NSColor.black.setFill()
        path.fill()
        cg.restoreGState()
    }
    cg.saveGState()
    path.addClip()
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false,
               hints: [.interpolation: NSImageInterpolation.high.rawValue])
    cg.restoreGState()
    NSColor.white.withAlphaComponent(0.14).setStroke()
    path.lineWidth = 2
    path.stroke()
}

context.flushGraphics()
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("no png") }
try png.write(to: URL(fileURLWithPath: arguments[2]))
print("wrote \(arguments[2]) \(spec.width)x\(spec.height)")
