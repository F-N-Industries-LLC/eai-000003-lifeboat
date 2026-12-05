import SwiftUI

// The shared building blocks: the row, the grid tile, the section heading, the empty state, small
// buttons and key caps. Every one carries its own VoiceOver label and traits.

/// How a row looks right now.
public struct RowAppearance: Equatable, Sendable {
    public var isActive = false
    public var isHovered = false
    public var isPressed = false
    /// Drawn with a ring while the keyboard is moving through the list.
    public var isFocused = false
    /// The row something being dragged would land in.
    public var isDropTarget = false
    /// One of several selected rows.
    public var isSelected = false

    public init(isActive: Bool = false, isHovered: Bool = false, isPressed: Bool = false, isFocused: Bool = false,
                isDropTarget: Bool = false, isSelected: Bool = false) {
        self.isActive = isActive
        self.isHovered = isHovered
        self.isPressed = isPressed
        self.isFocused = isFocused
        self.isDropTarget = isDropTarget
        self.isSelected = isSelected
    }
}

/// The background every row shares: a raised pill for the active row, a quiet fill under the
/// pointer, a ring for keyboard focus, and with increased contrast an outline on the active row.
public struct RowBackground: View {
    public var appearance: RowAppearance
    public var radius: CGFloat
    @Environment(\.lbTheme) private var theme

    public init(_ appearance: RowAppearance, radius: CGFloat = LBRadius.row) {
        self.appearance = appearance
        self.radius = radius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if appearance.isActive {
                shape.fill(theme.raised.color)
                    .shadow(color: .black.opacity(theme.isDark ? 0 : 0.07), radius: 1.5, x: 0, y: 0.5)
                if let outline = theme.activeOutline {
                    shape.strokeBorder(outline.color, lineWidth: 1.5)
                }
            } else if appearance.isDropTarget || appearance.isPressed {
                shape.fill(theme.pressed.color)
            } else if appearance.isSelected {
                shape.fill(theme.base.mixed(with: theme.accent, theme.isDark ? 0.3 : 0.18).color)
            } else if appearance.isHovered {
                shape.fill(theme.hover.color)
            }
            if appearance.isFocused {
                shape.strokeBorder(theme.accent.color, lineWidth: 2)
            }
        }
    }
}

/// A one-line row: icon, title, and whatever sits at the trailing edge.
public struct LBRow<Leading: View, Trailing: View>: View {
    public var title: String
    public var subtitle: String?
    public var appearance: RowAppearance
    /// Quieter ink, for an item whose page is closed.
    public var isDimmed: Bool
    public var leading: Leading
    public var trailing: Trailing

    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    public init(title: String, subtitle: String? = nil, appearance: RowAppearance = RowAppearance(), isDimmed: Bool = false,
                @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.appearance = appearance
        self.isDimmed = isDimmed
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: LBSpacing.m) {
            leading
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(appearance.isActive ? type.rowEmphasis : type.row)
                    .foregroundStyle((isDimmed ? theme.textSecondary : theme.textPrimary).color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(type.caption).foregroundStyle(theme.textTertiary.color).lineLimit(1)
                }
            }
            Spacer(minLength: LBSpacing.xs)
            trailing
        }
        .padding(.horizontal, LBSpacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RowBackground(appearance))
        .contentShape(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous))
    }
}

/// The heading of a zone, with an optional control at its trailing edge.
public struct SectionHeader<Accessory: View>: View {
    public var title: String
    public var accessory: Accessory
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    public init(_ title: String, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.accessory = accessory()
    }

    public var body: some View {
        HStack(spacing: LBSpacing.s) {
            Text(title)
                .font(type.section)
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            accessory
        }
        .padding(.horizontal, LBSpacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.bottom, LBSpacing.xs)
    }
}

public extension SectionHeader where Accessory == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

/// A small borderless button showing one symbol, for the edges of rows and headings.
public struct IconButton: View {
    public var systemName: String
    public var label: String
    public var hint: String?
    public var side: CGFloat
    public var action: () -> Void

    @Environment(\.lbTheme) private var theme
    @State private var isHovered = false

    public init(_ systemName: String, label: String, hint: String? = nil, side: CGFloat = 20, action: @escaping () -> Void) {
        self.systemName = systemName
        self.label = label
        self.hint = hint
        self.side = side
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: side * 0.55, weight: .semibold))
                .foregroundStyle((isHovered ? theme.textPrimary : theme.textSecondary).color)
                .frame(width: side, height: side)
                .background(RoundedRectangle(cornerRadius: side * 0.3, style: .continuous)
                    .fill(isHovered ? theme.pressed.color : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityHint(hint ?? "")
    }
}

/// A text button with a quiet fill: "Clear", "Undo", "Restore".
public struct PillButton: View {
    public enum Kind: Sendable { case quiet, prominent, destructive }

    public var title: String
    public var systemName: String?
    public var kind: Kind
    public var action: () -> Void

    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    public init(_ title: String, systemName: String? = nil, kind: Kind = .quiet, action: @escaping () -> Void) {
        self.title = title
        self.systemName = systemName
        self.kind = kind
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: LBSpacing.xs) {
                if let systemName { Image(systemName: systemName).font(.system(size: 10, weight: .semibold)) }
                Text(title).font(type.caption.weight(.medium))
            }
            .foregroundStyle(ink.color)
            .padding(.horizontal, LBSpacing.m)
            .padding(.vertical, LBSpacing.xs)
            .background(Capsule(style: .continuous).fill(fill))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
    }

    private var ink: RGB {
        switch kind {
        case .quiet: return isHovered ? theme.textPrimary : theme.textSecondary
        case .prominent: return theme.onAccent
        case .destructive: return theme.danger
        }
    }

    private var fill: Color {
        switch kind {
        case .quiet: return (isHovered ? theme.pressed : theme.hover).color
        case .prominent: return theme.accentFill.color(opacity: isHovered ? 0.88 : 1)
        case .destructive: return theme.danger.color(opacity: isHovered ? 0.2 : 0.12)
        }
    }
}

/// What a zone shows when it has nothing in it: a symbol, a sentence, and at most one action.
public struct EmptyState: View {
    public var systemName: String
    public var title: String
    public var message: String?
    public var actionTitle: String?
    public var action: (() -> Void)?

    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    public init(systemName: String, title: String, message: String? = nil, actionTitle: String? = nil,
                action: (() -> Void)? = nil) {
        self.systemName = systemName
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: LBSpacing.m) {
            Image(systemName: systemName)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)
            Text(title).font(type.headline).foregroundStyle(theme.textPrimary.color)
                .multilineTextAlignment(.center)
            if let message {
                Text(message).font(type.row).foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                PillButton(actionTitle, kind: .prominent, action: action)
                    .padding(.top, LBSpacing.xs)
            }
        }
        .padding(LBSpacing.xl)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// A shortcut drawn as key caps: "⌃⌘S".
public struct KeyCaps: View {
    public var display: String
    public var spoken: String
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    public init(display: String, spoken: String) {
        self.display = display
        self.spoken = spoken
    }

    public var body: some View {
        Text(display)
            .font(type.key)
            .foregroundStyle(theme.textSecondary.color)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(theme.hover.color))
            .accessibilityLabel(spoken)
    }
}

/// A hairline across a zone.
public struct Hairline: View {
    @Environment(\.lbTheme) private var theme
    public init() {}
    public var body: some View {
        Rectangle().fill(theme.separator.color).frame(height: 1).accessibilityHidden(true)
    }
}
