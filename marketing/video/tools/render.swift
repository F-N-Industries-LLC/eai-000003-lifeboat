// Renders a short video's frames from a timeline (written by build.py) and the app's own captures.
//
// Everything of the product on screen is a PNG that Lifeboat drew of itself (`--demo --snapshot`),
// moved, scaled, cropped and cross-faded. This tool only adds what is around it: a gradient backdrop
// drawn here, a drop shadow, rounded clipping, and typeset caption text. Nothing is drawn by an
// image model and no interface is drawn by hand.
//
//   render <timeline.json>                     raw BGRA frames on stdout, for ffmpeg
//   render <timeline.json> --png <out> --at <seconds> [--no-subtitles]   one frame as PNG (covers, checks)

import AppKit
import CoreGraphics
import Foundation
import ImageIO

// MARK: Timeline

struct Timeline: Decodable {
    struct Rect: Decodable { var x: Double; var y: Double; var w: Double; var h: Double }
    struct TextBox: Decodable { var x: Double; var y: Double; var w: Double; var size: Double }
    struct Layout: Decodable { var caption: TextBox; var box: Rect; var subtitle: TextBox }
    struct Background: Decodable { var colors: [String]; var angle: Double; var glow: String }
    struct Frame: Decodable {
        var path: String; var start: Double; var end: Double
        // Per-frame placement, for sequences that move between windows of different sizes.
        var width: Double?; var align: String?; var anchorFrom: [Double]?; var anchorTo: [Double]?
    }
    struct Visual: Decodable {
        var kind: String                 // "frames" or "endcard"
        var frames: [Frame]?
        var width: Double?               // displayed width in pixels; nil fits the box
        var align: String?               // "top" or "center" when the picture is shorter than the box
        var anchorFrom: [Double]?        // where a picture larger than the box is cropped, 0...1 per axis
        var anchorTo: [Double]?
        var zoomFrom: Double?
        var zoomTo: Double?
        var stepFade: Double?            // cross-fade between successive frames of a sequence
        var panWindow: [Double]?         // the part of the beat (0...1) in which the pan and zoom happen
        var lines: [String]?             // end card text
        var image: String?               // end card mark
    }
    struct Beat: Decodable { var start: Double; var end: Double; var caption: String; var visual: Visual }
    struct Subtitle: Decodable { var start: Double; var end: Double; var text: String }

    var width: Int
    var height: Int
    var fps: Int
    var duration: Double
    var crossfade: Double
    var layout: Layout
    var background: Background
    var beats: [Beat]
    var subtitles: [Subtitle]
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: render <timeline.json> [--png <out> --at <seconds>]\n".utf8))
    exit(2)
}
let timeline = try JSONDecoder().decode(Timeline.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
var pngOut: String?
var pngAt = 0.0
if let i = args.firstIndex(of: "--png"), i + 1 < args.count { pngOut = args[i + 1] }
if let i = args.firstIndex(of: "--at"), i + 1 < args.count { pngAt = Double(args[i + 1]) ?? 0 }
let showsSubtitles = !args.contains("--no-subtitles")

let W = CGFloat(timeline.width), H = CGFloat(timeline.height)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: String, alpha: CGFloat = 1) -> NSColor {
    var value: UInt64 = 0
    Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
    return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                   blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
}

func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
func ease(_ t: Double) -> Double { let c = min(max(t, 0), 1); return c * c * (3 - 2 * c) }

// MARK: Images

var cache: [String: CGImage] = [:]
func image(_ path: String) -> CGImage {
    if let hit = cache[path] { return hit }
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        FileHandle.standardError.write(Data("render: cannot read \(path)\n".utf8))
        exit(1)
    }
    cache[path] = img
    return img
}

// MARK: Drawing (top-left origin; the context is flipped once)

func makeContext() -> CGContext {
    let ctx = CGContext(data: nil, width: timeline.width, height: timeline.height, bitsPerComponent: 8, bytesPerRow: timeline.width * 4,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.translateBy(x: 0, y: H)
    ctx.scaleBy(x: 1, y: -1)
    ctx.interpolationQuality = .high
    return ctx
}

/// The backdrop, drawn once: a linear gradient. The glow is drawn per frame so it can drift.
let backdrop: CGImage = {
    let ctx = makeContext()
    let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    NSGradient(colors: timeline.background.colors.map { color($0) })?
        .draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: CGFloat(timeline.background.angle))
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}()

func drawImage(_ ctx: CGContext, _ img: CGImage, in rect: CGRect) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    ctx.restoreGState()
}

func drawBackground(_ ctx: CGContext, t: Double) {
    drawImage(ctx, backdrop, in: CGRect(x: 0, y: 0, width: W, height: H))
    let glow = timeline.background.glow
    let colors = [color(glow, alpha: 0.5).cgColor, color(glow, alpha: 0).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
    let phase = t / max(timeline.duration, 1)
    let center = CGPoint(x: W * CGFloat(0.75 - 0.25 * phase), y: H * CGFloat(0.28 + 0.12 * sin(phase * .pi)))
    ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: W * 0.95, options: [])
}

/// One capture placed in the box: scaled, cropped to the box when larger, with a soft shadow.
func drawCapture(_ ctx: CGContext, _ frame: Timeline.Frame, visual base: Timeline.Visual, progress p: Double, alpha: CGFloat) {
    let img = image(frame.path)
    var visual = base
    if let w = frame.width { visual.width = w }
    if let a = frame.align { visual.align = a }
    if let a = frame.anchorFrom { visual.anchorFrom = a; visual.anchorTo = frame.anchorTo ?? a }
    let box = timeline.layout.box
    let iw = Double(img.width), ih = Double(img.height)
    let base = visual.width.map { $0 / iw } ?? min(box.w / iw, box.h / ih, 1.25)
    let window = visual.panWindow ?? [0, 1]
    let m = ease((p - window[0]) / max(window[1] - window[0], 0.01))
    let zoom = lerp(visual.zoomFrom ?? 1, visual.zoomTo ?? 1, m)
    let s = base * zoom
    let dw = iw * s, dh = ih * s
    let from = visual.anchorFrom ?? [0.5, 0], to = visual.anchorTo ?? (visual.anchorFrom ?? [0.5, 0])
    let ax = lerp(from[0], to[0], m), ay = lerp(from[1], to[1], m)

    var x: Double, y: Double, vw: Double, vh: Double
    if dw <= box.w { x = box.x + (box.w - dw) / 2; vw = dw } else { x = box.x + (box.w - dw) * ax; vw = box.w }
    if dh <= box.h {
        y = (visual.align ?? "center") == "top" ? box.y : box.y + (box.h - dh) / 2
        vh = dh
    } else { y = box.y + (box.h - dh) * ay; vh = box.h }
    let viewport = CGRect(x: max(x, box.x), y: max(y, box.y), width: vw, height: vh)
    let picture = CGRect(x: x, y: y, width: dw, height: dh)
    let radius = CGFloat(max(14, min(28, 20 * s)))

    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 48, color: NSColor(white: 0, alpha: 0.45).cgColor)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.addPath(CGPath(roundedRect: viewport, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.clip()
    drawImage(ctx, img, in: picture)
    ctx.endTransparencyLayer()
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

func paragraph(_ alignment: NSTextAlignment = .center) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineBreakMode = .byWordWrapping
    style.lineSpacing = 2
    return style
}

func textAttributes(size: Double, weight: NSFont.Weight, alpha: CGFloat = 1, shadow: Bool = true) -> [NSAttributedString.Key: Any] {
    var attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: CGFloat(size), weight: weight),
        .foregroundColor: NSColor(white: 1, alpha: alpha),
        .paragraphStyle: paragraph(),
        .kern: -0.4,
    ]
    if shadow {
        let s = NSShadow()
        s.shadowColor = NSColor(white: 0, alpha: 0.45 * alpha)
        s.shadowOffset = NSSize(width: 0, height: -2)
        s.shadowBlurRadius = 10
        attributes[.shadow] = s
    }
    return attributes
}

/// Text centred in a column, top at `y`. Returns the height used.
@discardableResult
func drawText(_ text: String, x: Double, y: Double, width: Double, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    let string = NSAttributedString(string: text, attributes: attributes)
    let bounds = string.boundingRect(with: NSSize(width: width, height: 2000), options: [.usesLineFragmentOrigin, .usesFontLeading])
    string.draw(with: NSRect(x: x, y: y, width: width, height: ceil(bounds.height) + 4), options: [.usesLineFragmentOrigin, .usesFontLeading])
    return ceil(bounds.height)
}

/// A headline too wide for one line is broken into two lines of about equal width, so a line
/// never holds a single stranded word.
func balanced(_ text: String, width: Double, attributes: [NSAttributedString.Key: Any]) -> String {
    func measure(_ s: String) -> Double { Double(NSAttributedString(string: s, attributes: attributes).size().width) }
    guard measure(text) > width else { return text }
    let words = text.split(separator: " ").map(String.init)
    guard words.count > 1 else { return text }
    var best = text, bestWidth = Double.infinity
    for cut in 1..<words.count {
        let first = words[..<cut].joined(separator: " "), second = words[cut...].joined(separator: " ")
        let widest = max(measure(first), measure(second))
        if widest <= width, widest < bestWidth { best = first + "\n" + second; bestWidth = widest }
    }
    return best
}

func drawCaption(_ text: String, alpha: CGFloat) {
    guard !text.isEmpty, alpha > 0.001 else { return }
    let c = timeline.layout.caption
    let attributes = textAttributes(size: c.size, weight: .bold, alpha: alpha)
    drawText(balanced(text, width: c.w, attributes: attributes), x: c.x, y: c.y, width: c.w, attributes: attributes)
}

func drawSubtitle(_ ctx: CGContext, _ text: String, alpha: CGFloat) {
    guard alpha > 0.001 else { return }
    let box = timeline.layout.subtitle
    let attributes = textAttributes(size: box.size, weight: .semibold, alpha: alpha, shadow: false)
    let string = NSAttributedString(string: text, attributes: attributes)
    let inner = box.w - 56
    let bounds = string.boundingRect(with: NSSize(width: inner, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading])
    // The pill hugs the longest line.
    let pillWidth = min(box.w, ceil(bounds.width) + 56)
    let pill = CGRect(x: box.x + (box.w - pillWidth) / 2, y: box.y, width: pillWidth, height: ceil(bounds.height) + 30)
    ctx.saveGState()
    ctx.setFillColor(NSColor(white: 0, alpha: 0.55 * alpha).cgColor)
    ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 22, cornerHeight: 22, transform: nil))
    ctx.fillPath()
    ctx.restoreGState()
    string.draw(with: NSRect(x: pill.minX + 28, y: pill.minY + 15, width: pill.width - 56, height: ceil(bounds.height) + 4),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
}

func drawEndCard(_ ctx: CGContext, visual: Timeline.Visual, progress p: Double, alpha: CGFloat) {
    let box = timeline.layout.box
    var y = box.y + box.h * 0.12
    ctx.saveGState()
    ctx.setAlpha(alpha)
    if let mark = visual.image {
        let img = image(mark)
        let size = min(220.0, box.h * 0.3) * lerp(0.96, 1.0, ease(p))
        drawImage(ctx, img, in: CGRect(x: box.x + (box.w - size) / 2, y: y, width: size, height: size))
        y += size + 40
    }
    let lines = visual.lines ?? []
    for (index, line) in lines.enumerated() {
        let size: Double = index == 0 ? 92 : (index == 1 ? 54 : 38)
        let weight: NSFont.Weight = index == 0 ? .heavy : (index == 1 ? .semibold : .medium)
        let used = drawText(line, x: box.x, y: y, width: box.w, attributes: textAttributes(size: size, weight: weight, alpha: index >= 2 ? 0.85 : 1))
        y += Double(used) + (index == 0 ? 18 : 26)
    }
    ctx.restoreGState()
}

// MARK: One frame

func render(at t: Double, into ctx: CGContext) {
    let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    drawBackground(ctx, t: t)

    let half = timeline.crossfade / 2
    for beat in timeline.beats {
        // Each beat fades in across its start and out across its end, so neighbours cross-fade.
        let first = beat.start <= 0.001, last = beat.end >= timeline.duration - 0.001
        let fadeIn = first ? 1 : ease((t - (beat.start - half)) / timeline.crossfade)
        let fadeOut = last ? 1 : 1 - ease((t - (beat.end - half)) / timeline.crossfade)
        let alpha = CGFloat(min(fadeIn, fadeOut))
        guard alpha > 0.001 else { continue }
        let p = (t - beat.start) / max(beat.end - beat.start, 0.01)
        let visual = beat.visual
        if visual.kind == "endcard" {
            drawEndCard(ctx, visual: visual, progress: p, alpha: alpha)
        } else if let frames = visual.frames, !frames.isEmpty {
            let index = frames.lastIndex(where: { $0.start <= t }) ?? 0
            let current = frames[index]
            let fade = visual.stepFade ?? 0.12
            let f = index == 0 ? 1 : ease((t - current.start) / fade)
            if f < 1 {
                drawCapture(ctx, frames[index - 1], visual: visual, progress: p, alpha: alpha * CGFloat(1 - f))
            }
            drawCapture(ctx, current, visual: visual, progress: p, alpha: alpha * CGFloat(f))
        }
        // Headlines do not overlap: the old one is gone before the new one appears.
        let captionIn = first ? 1 : ease((t - beat.start) / half)
        let captionOut = last ? 1 : 1 - ease((t - (beat.end - half)) / half)
        drawCaption(beat.caption, alpha: CGFloat(max(0, min(captionIn, captionOut))))
    }

    // One line at a time. A line that follows straight on from another replaces it at once; a line
    // after a pause fades in, and a line before a pause fades out.
    let subs = timeline.subtitles
    if showsSubtitles, let i = subs.lastIndex(where: { $0.start - 0.08 <= t }), t < subs[i].end + 0.08 {
        let line = subs[i]
        let joinedBefore = i > 0 && line.start - subs[i - 1].end < 0.1
        let joinedAfter = i + 1 < subs.count && subs[i + 1].start - line.end < 0.1
        let fadeIn = joinedBefore ? 1 : ease((t - (line.start - 0.08)) / 0.16)
        let fadeOut = joinedAfter ? 1 : 1 - ease((t - (line.end - 0.08)) / 0.16)
        drawSubtitle(ctx, line.text, alpha: CGFloat(min(fadeIn, fadeOut)))
    }
    NSGraphicsContext.restoreGraphicsState()
}

// MARK: Output

if let pngOut {
    let ctx = makeContext()
    render(at: pngAt, into: ctx)
    let url = URL(fileURLWithPath: pngOut) as CFURL
    guard let dest = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil) else { exit(1) }
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    exit(0)
}

let total = Int((timeline.duration * Double(timeline.fps)).rounded(.up))
let ctx = makeContext()
let out = FileHandle.standardOutput
for n in 0..<total {
    autoreleasepool {
        ctx.clear(CGRect(x: 0, y: 0, width: W, height: H))
        render(at: Double(n) / Double(timeline.fps), into: ctx)
        let bytes = UnsafeRawBufferPointer(start: ctx.data, count: timeline.width * timeline.height * 4)
        out.write(Data(bytes))
    }
}
