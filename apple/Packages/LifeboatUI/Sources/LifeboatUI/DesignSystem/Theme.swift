import SwiftUI

/// Every colour the interface uses, already resolved for light or dark, for normal or increased
/// contrast, and for the active Space's colour.
///
/// Surfaces are opaque. The Space's colour is laid over the base at about 7 percent in light and
/// 11 percent in dark, which is enough to tell Spaces apart at a glance and never enough to make
/// text hard to read.
public struct LifeboatTheme: Equatable, Sendable {
    public var isDark: Bool
    public var isHighContrast: Bool
    /// The Space's own colour, as stored.
    public var spaceColor: RGB

    public init(isDark: Bool, isHighContrast: Bool = false, spaceColor: RGB = LifeboatTheme.neutralSpaceColor) {
        self.isDark = isDark
        self.isHighContrast = isHighContrast
        self.spaceColor = spaceColor
    }

    public init(isDark: Bool, isHighContrast: Bool = false, spaceHex: String?) {
        self.init(isDark: isDark, isHighContrast: isHighContrast,
                  spaceColor: spaceHex.flatMap(RGB.init(hex:)) ?? LifeboatTheme.neutralSpaceColor)
    }

    /// Used where no Space is active.
    public static let neutralSpaceColor = RGB(hex: "#64748B")!
    /// How much of the Space's colour lies over the base.
    public static let lightTint = 0.07
    public static let darkTint = 0.11

    public static let light = LifeboatTheme(isDark: false)
    public static let dark = LifeboatTheme(isDark: true)

    // MARK: Surfaces

    /// The untinted backing of every panel.
    public var neutralBase: RGB { isDark ? RGB(hex: "#1D1E21")! : RGB(hex: "#F5F4F2")! }
    /// How much of the Space colour is in `base`.
    public var tintAmount: Double { isDark ? Self.darkTint : Self.lightTint }
    /// The sidebar's background: the base with the Space tint.
    public var base: RGB { neutralBase.mixed(with: spaceColor, tintAmount) }
    /// A surface that sits above the base: the active row, cards, fields.
    public var raised: RGB {
        guard isDark else { return RGB.white.mixed(with: base, isHighContrast ? 0 : 0.08) }
        // Lifted towards white, but never so far that the text on it drops under 7 to 1 (a very
        // pale Space colour has already lightened the base).
        var amount = isHighContrast ? 0.2 : 0.13
        var surface = base.mixed(with: .white, amount)
        while amount > 0.02, textPrimary.contrast(with: surface) < 7 {
            amount -= 0.02
            surface = base.mixed(with: .white, amount)
        }
        return surface
    }
    /// The background of windows that are not tinted by a Space: the command bar and the archive.
    public var window: RGB { isDark ? RGB(hex: "#222326")! : RGB(hex: "#FBFAF9")! }
    /// Wells inside a window: the search field, list backgrounds.
    public var well: RGB { isDark ? RGB(hex: "#2B2C30")! : RGB(hex: "#F0EFEC")! }

    // MARK: Ink

    private var inkBase: RGB { isDark ? .white : RGB(hex: "#1B1B1F")! }
    private func ink(_ amount: Double, on background: RGB) -> RGB { background.mixed(with: inkBase, amount) }

    public var textPrimary: RGB { ink(isHighContrast ? 1 : 0.92, on: base) }
    /// Secondary text keeps at least 4.5 to 1 against the base whatever the Space's colour (7 to 1
    /// with increased contrast); the quietest text, used for captions and counts, at least 3 to 1.
    public var textSecondary: RGB {
        ink(isHighContrast ? 0.82 : 0.6, on: base).readable(on: base, ratio: isHighContrast ? 7 : 4.5)
    }
    public var textTertiary: RGB {
        ink(isHighContrast ? 0.68 : 0.42, on: base).readable(on: base, ratio: isHighContrast ? 4.5 : 3)
    }
    /// Hairlines between zones.
    public var separator: RGB { ink(isHighContrast ? 0.45 : (isDark ? 0.14 : 0.1), on: base) }
    /// The background of a row under the pointer.
    public var hover: RGB { ink(isDark ? 0.08 : 0.055, on: base) }
    /// The background of a row being pressed, and of the row a drop will land in.
    public var pressed: RGB { ink(isDark ? 0.14 : 0.1, on: base) }
    /// The outline of the active row. Only drawn with increased contrast, where a fill alone is too faint.
    public var activeOutline: RGB? { isHighContrast ? ink(0.7, on: base) : nil }

    // MARK: The Space's colour as ink and fill

    /// The Space's colour made readable on the base: for icons, the insertion line and focus rings.
    public var accent: RGB { spaceColor.readable(on: base, ratio: isHighContrast ? 7 : 3.2) }
    /// The fill of a letter tile.
    public var tileFill: RGB { base.mixed(with: spaceColor, isDark ? 0.34 : 0.2) }
    /// The letter on a letter tile.
    public var tileInk: RGB { spaceColor.readable(on: tileFill, ratio: isHighContrast ? 7 : 4.5) }
    /// The fill of a favorite tile.
    public var favoriteFill: RGB { isDark ? base.mixed(with: .white, 0.07) : base.mixed(with: .white, 0.6) }
    /// A solid button in the Space's colour, and the text on it.
    public var accentFill: RGB { spaceColor.readable(on: .white, ratio: 3.4) }
    public var onAccent: RGB { .white }

    /// Says something went wrong, without shouting.
    public var warning: RGB { isDark ? RGB(hex: "#F5B544")! : RGB(hex: "#B26A00")! }
    public var danger: RGB { isDark ? RGB(hex: "#FF7B72")! : RGB(hex: "#C62F2F")! }

    /// A theme with the same appearance for a different Space.
    public func tinted(by hex: String?) -> LifeboatTheme {
        LifeboatTheme(isDark: isDark, isHighContrast: isHighContrast, spaceHex: hex)
    }

    /// The same theme with no Space tint, for windows shared by every Space.
    public var untinted: LifeboatTheme {
        var copy = self
        copy.spaceColor = isDark ? RGB(hex: "#8A8F98")! : RGB(hex: "#5B6470")!
        return copy
    }
}

private struct LifeboatThemeKey: EnvironmentKey {
    static let defaultValue = LifeboatTheme.light
}

private struct LBTypeKey: EnvironmentKey {
    static let defaultValue = LBType.standard
}

private struct LifeboatNowKey: EnvironmentKey {
    static let defaultValue: @Sendable () -> Date = { Date() }
}

public extension EnvironmentValues {
    /// The resolved colours. Set by `ThemedRoot`.
    var lbTheme: LifeboatTheme {
        get { self[LifeboatThemeKey.self] }
        set { self[LifeboatThemeKey.self] = newValue }
    }

    var lbType: LBType {
        get { self[LBTypeKey.self] }
        set { self[LBTypeKey.self] = newValue }
    }

    /// What time it is. The demo and the tests pin it so that "2 hours ago" reads the same every run.
    var lbNow: @Sendable () -> Date {
        get { self[LifeboatNowKey.self] }
        set { self[LifeboatNowKey.self] = newValue }
    }
}

/// How a root view gets its theme: from the system's appearance and contrast setting, and from
/// the colour of a Space. Every window's content is wrapped in one.
public struct ThemedRoot<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    private let spaceHex: String?
    private let isTinted: Bool
    private let forcedContrast: Bool?
    private let content: Content

    /// - Parameters:
    ///   - spaceHex: the active Space's colour; nil gives the neutral colour.
    ///   - isTinted: false for windows shared by every Space.
    ///   - increasedContrast: set to force the variant (the snapshot harness does); nil follows the system.
    public init(spaceHex: String?, isTinted: Bool = true, increasedContrast: Bool? = nil, @ViewBuilder content: () -> Content) {
        self.spaceHex = spaceHex
        self.isTinted = isTinted
        self.forcedContrast = increasedContrast
        self.content = content()
    }

    public var body: some View {
        let theme = LifeboatTheme(isDark: colorScheme == .dark,
                                  isHighContrast: forcedContrast ?? (contrast == .increased), spaceHex: spaceHex)
        content
            .environment(\.lbTheme, isTinted ? theme : theme.untinted)
            .tint((isTinted ? theme : theme.untinted).accent.color)
    }
}
