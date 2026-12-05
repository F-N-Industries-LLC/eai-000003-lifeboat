import AppKit
import SwiftUI

/// An opaque sRGB colour as three numbers from 0 to 1. Lifeboat computes its colours itself rather
/// than leaning on vibrancy, so a panel looks the same on screen and in a rendered picture.
public struct RGB: Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = min(1, max(0, red))
        self.green = min(1, max(0, green))
        self.blue = min(1, max(0, blue))
    }

    /// Reads `#RRGGBB` or `RRGGBB` (also the short `#RGB`). Nil for anything else.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    public init(white: Double) { self.init(white, white, white) }

    public var hex: String {
        func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// This colour with `fraction` of `other` laid over it: 0 gives this colour, 1 gives `other`.
    public func mixed(with other: RGB, _ fraction: Double) -> RGB {
        let t = min(1, max(0, fraction))
        return RGB(red + (other.red - red) * t, green + (other.green - green) * t, blue + (other.blue - blue) * t)
    }

    /// Relative luminance as WCAG defines it.
    public var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The WCAG contrast ratio between two colours, from 1 to 21.
    public func contrast(with other: RGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This colour moved towards black or white, one small step at a time, until it reaches
    /// `ratio` against `background`. Used so that a Space's colour is always readable as ink.
    public func readable(on background: RGB, ratio: Double = 4.5) -> RGB {
        let towards: RGB = background.luminance > 0.4 ? .black : .white
        var result = self
        var step = 0.0
        while result.contrast(with: background) < ratio, step < 1 {
            step += 0.04
            result = mixed(with: towards, step)
        }
        return result
    }

    public static let black = RGB(0, 0, 0)
    public static let white = RGB(1, 1, 1)

    public var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
    public func color(opacity: Double) -> Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity) }
    public var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}
