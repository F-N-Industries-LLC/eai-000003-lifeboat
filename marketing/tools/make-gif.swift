// Makes an animated GIF from a sequence of REAL captures of the app, with ImageIO only.
//
// Each frame is one capture, scaled to a common height and nothing else: no pixel of the product
// is drawn, altered or invented here. Frames of different widths are centred on a canvas as wide
// as the widest frame, filled with a plain colour (white unless --background gives another), which
// also shows through the captures' transparent rounded corners. GIF holds 256 colours per frame,
// so ImageIO reduces each frame's palette; that is the only change to the captured pixels.
//
// Usage:
//   swift make-gif.swift --out <file.gif> [--height 900] [--delay 1.4] [--background #RRGGBB] <frame.png>...
//
// Example (the Spaces animation in marketing/images):
//   swift marketing/tools/make-gif.swift --out marketing/images/spaces-switching.gif --height 900 --delay 1.4 \
//     marketing/captures/mac/sidebar-work-light.png marketing/captures/mac/sidebar-personal-light.png \
//     marketing/captures/mac/sidebar-side-project-light.png marketing/captures/mac/sidebar-reading-light.png
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

var output: String?
var height = 900
var delay = 1.4
var background = "#FFFFFF"
var frames: [String] = []

var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--out": output = arguments.isEmpty ? nil : arguments.removeFirst()
    case "--height": height = Int(arguments.isEmpty ? "" : arguments.removeFirst()) ?? height
    case "--delay": delay = Double(arguments.isEmpty ? "" : arguments.removeFirst()) ?? delay
    case "--background": background = arguments.isEmpty ? background : arguments.removeFirst()
    default: frames.append(argument)
    }
}
guard let output, !frames.isEmpty else {
    FileHandle.standardError.write(Data("usage: swift make-gif.swift --out <file.gif> [--height N] [--delay S] [--background #RRGGBB] <frame.png>...\n".utf8))
    exit(2)
}

func rgb(_ hex: String) -> CGColor {
    var value: UInt64 = 0
    Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
    return CGColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                   blue: CGFloat(value & 0xFF) / 255, alpha: 1)
}

// Load every capture and work out the scaled size of each.
var images: [CGImage] = []
for path in frames {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        FileHandle.standardError.write(Data("cannot read \(path)\n".utf8))
        exit(1)
    }
    images.append(image)
}
let sizes = images.map { image in
    (width: Int((Double(image.width) * Double(height) / Double(image.height)).rounded()), height: height)
}
let canvasWidth = sizes.map(\.width).max() ?? 1

guard let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: output) as CFURL,
                                                        UTType.gif.identifier as CFString, images.count, nil) else {
    FileHandle.standardError.write(Data("cannot write \(output)\n".utf8))
    exit(1)
}
CGImageDestinationSetProperties(destination, [
    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
] as CFDictionary)

for (image, size) in zip(images, sizes) {
    guard let context = CGContext(data: nil, width: canvasWidth, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
    context.setFillColor(rgb(background))
    context.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: height))
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: (canvasWidth - size.width) / 2, y: 0, width: size.width, height: size.height))
    guard let frame = context.makeImage() else { exit(1) }
    CGImageDestinationAddImage(destination, frame, [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay],
    ] as CFDictionary)
}
guard CGImageDestinationFinalize(destination) else {
    FileHandle.standardError.write(Data("could not finish \(output)\n".utf8))
    exit(1)
}
print("wrote \(output) \(canvasWidth)x\(height), \(images.count) frames")
