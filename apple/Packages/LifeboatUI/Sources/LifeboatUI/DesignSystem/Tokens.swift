import SwiftUI

/// The fixed measures of Lifeboat's interface. Every view takes its spacing, radii, type and
/// timing from here, so the whole app changes together.
public enum LBSpacing {
    public static let hairline: CGFloat = 1
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 6
    public static let m: CGFloat = 8
    public static let l: CGFloat = 12
    public static let xl: CGFloat = 16
    public static let xxl: CGFloat = 24
    public static let xxxl: CGFloat = 32
}

public enum LBRadius {
    /// Rows and small controls.
    public static let row: CGFloat = 8
    /// Letter tiles and icon wells.
    public static let tile: CGFloat = 6
    /// Favorite tiles and cards.
    public static let card: CGFloat = 11
    /// Whole panels.
    public static let panel: CGFloat = 14
}

/// The type scale. `scale` is the sidebar's text-size setting; 1 is the default.
public struct LBType: Equatable, Sendable {
    public var scale: CGFloat

    public init(scale: CGFloat = 1) {
        self.scale = min(1.5, max(0.85, scale))
    }

    /// Row titles in the sidebar and lists.
    public var row: Font { .system(size: 13 * scale) }
    public var rowEmphasis: Font { .system(size: 13 * scale, weight: .medium) }
    /// Second lines, addresses, counts.
    public var caption: Font { .system(size: 11 * scale) }
    /// Section headings ("Pinned", "Open tabs").
    public var section: Font { .system(size: 11 * scale, weight: .semibold) }
    /// The Space's name at the top of the sidebar, and panel titles.
    public var title: Font { .system(size: 14 * scale, weight: .semibold) }
    /// Headlines in empty states and editors.
    public var headline: Font { .system(size: 15 * scale, weight: .semibold) }
    /// The command bar's field.
    public var field: Font { .system(size: 20, weight: .regular) }
    /// A result row of the command bar.
    public var result: Font { .system(size: 14) }
    /// Letters inside icon tiles. `side` is the tile's side.
    public func tileLetter(side: CGFloat) -> Font { .system(size: side * 0.52, weight: .semibold, design: .rounded) }
    /// Key caps.
    public var key: Font { .system(size: 11, weight: .medium, design: .rounded) }

    public static let standard = LBType()
}

/// Timing. Views ask for an animation through `LBMotion.animation`, which gives a plain fade (or
/// nothing) when the user has asked macOS to reduce motion.
public enum LBMotion {
    public static let quick: Double = 0.14
    public static let standard: Double = 0.22

    /// A spring for things that move, or a short fade when motion is reduced.
    public static func move(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: quick) : .spring(response: 0.3, dampingFraction: 0.86)
    }

    /// For hover and selection changes: always a short fade.
    public static var fade: Animation { .easeOut(duration: quick) }

    /// The transition for something that appears from an edge: a slide normally, a fade when motion is reduced.
    public static func appear(from edge: Edge, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

/// The measures of the sidebar's rows. They are exact: the sidebar places rows by arithmetic and
/// builds only the ones near the visible band, so nothing here may depend on measuring a view.
public struct SidebarMetrics: Equatable, Sendable {
    public var scale: CGFloat
    public var isCompact: Bool

    public init(scale: CGFloat = 1, isCompact: Bool = false) {
        self.scale = min(1.5, max(0.85, scale))
        self.isCompact = isCompact
    }

    public static let standard = SidebarMetrics()

    /// The height one row takes in the list, including the gap to the next.
    public var rowPitch: CGFloat { (32 * scale).rounded() }
    /// The gap between two rows' backgrounds.
    public var rowGap: CGFloat { 2 }
    /// The side of a site icon tile in a row.
    public var iconSide: CGFloat { (18 * scale).rounded() }
    /// How far each folder level moves a row to the right.
    public var indent: CGFloat { (14 * scale).rounded() }
    /// Space left and right of the list.
    public var horizontalInset: CGFloat { 8 }
    /// The height of a section heading.
    public var sectionHeaderHeight: CGFloat { (28 * scale).rounded() }
    /// The height of the divider with Clear between Pinned and Open.
    public var dividerHeight: CGFloat { (34 * scale).rounded() }
    /// The height of a favorite tile.
    public var favoriteTileHeight: CGFloat { (46 * scale).rounded() }
    public var favoriteGap: CGFloat { 6 }
    /// The smallest width a favorite tile may have before a column is dropped.
    public var favoriteMinimumTileWidth: CGFloat { 48 }
    /// Space above the first and below the last entry.
    public var verticalInset: CGFloat { 6 }
    /// Space below the favorites grid.
    public var favoritesBottomMargin: CGFloat { 10 }
    /// The height of a one-line hint inside an empty zone.
    public var hintHeight: CGFloat { (44 * scale).rounded() }

    /// How many favorite tiles fit in a row at this content width: between three and six.
    public func favoriteColumns(forWidth width: CGFloat) -> Int {
        let usable = max(0, width - horizontalInset * 2)
        let columns = Int((usable + favoriteGap) / (favoriteMinimumTileWidth + favoriteGap))
        return min(6, max(3, columns))
    }

    public func favoriteTileWidth(forWidth width: CGFloat) -> CGFloat {
        let columns = CGFloat(favoriteColumns(forWidth: width))
        let usable = max(0, width - horizontalInset * 2)
        return max(1, (usable - favoriteGap * (columns - 1)) / columns)
    }
}
