import AppKit
import BrowserDriverKit
import SwiftUI

// The common frame of setup and the import windows: a heading with a symbol, the step's content,
// and a row of buttons at the bottom, the default one on the right as on every Mac.

struct WizardScaffold<Content: View, Footer: View>: View {
    let symbol: String
    let title: String
    let subtitle: String?
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer
    @Environment(\.lbTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: LBSpacing.l) {
                Image(systemName: symbol)
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(theme.accent.color)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(theme.well.color))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, 34)
            .padding(.bottom, LBSpacing.l)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            // The buttons keep a full margin below them, as in a Mac dialog, not a strip's worth.
            HStack(spacing: LBSpacing.m) { footer() }
                .padding(.horizontal, LBSpacing.xxl)
                .padding(.top, LBSpacing.xl)
                .padding(.bottom, LBSpacing.xl + LBSpacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// A rounded box around a group of rows, as System Settings draws them.
struct BoxedGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}

/// A sentence that explains a permission or a limit, with a symbol in front.
struct NoteLine: View {
    enum Tone { case info, warning, problem, success }
    let text: String
    var tone: Tone = .info
    @Environment(\.lbTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LBSpacing.s) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(.system(size: 12)).foregroundStyle(tone == .info ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch tone {
        case .info: return "info.circle"
        case .warning: return "exclamationmark.triangle.fill"
        case .problem: return "xmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    private var color: Color {
        switch tone {
        case .info: return .secondary
        case .warning: return theme.warning.color
        case .problem: return theme.danger.color
        case .success: return .green
        }
    }
}

/// A browser's own icon when it is installed, otherwise a globe.
struct BrowserIcon: View {
    let bundleIdentifier: String
    var side: CGFloat = 32

    var body: some View {
        Group {
            if let image = Self.icon(for: bundleIdentifier) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "globe").font(.system(size: side * 0.6)).foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    @MainActor static func icon(for bundleIdentifier: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
