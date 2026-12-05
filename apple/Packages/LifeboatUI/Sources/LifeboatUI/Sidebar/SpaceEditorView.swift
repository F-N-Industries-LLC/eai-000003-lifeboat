import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The editor of one Space: name, colour, icon, home browser, Chromium profile, archive period,
/// and Delete. Every change is saved as it is made; there is no Save button.
public struct SpaceEditorView: View {
    private let model: LifeboatModel
    private let spaceID: SpaceID
    private let onClose: @MainActor () -> Void
    private let increasedContrast: Bool?

    public init(model: LifeboatModel, spaceID: SpaceID, increasedContrast: Bool? = nil,
                onClose: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.spaceID = spaceID
        self.increasedContrast = increasedContrast
        self.onClose = onClose
    }

    public var body: some View {
        let space = model.spaces.first { $0.id == spaceID }
        ThemedRoot(spaceHex: space?.color, increasedContrast: increasedContrast) {
            if let space {
                SpaceEditorForm(model: model, space: space, onClose: onClose)
            } else {
                // The Space was deleted (here or by Undo of its creation) while the editor was open.
                EmptyState(systemName: "square.stack.3d.up.slash", title: "This Space no longer exists.",
                           actionTitle: "Close") { onClose() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(EditorBackground())
            }
        }
    }
}

private struct EditorBackground: ViewModifier {
    @Environment(\.lbTheme) private var theme
    func body(content: Content) -> some View {
        content.background(theme.base.color)
    }
}

private struct SpaceEditorForm: View {
    let model: LifeboatModel
    let space: Space
    let onClose: @MainActor () -> Void

    @State private var name: String = ""
    @State private var emoji: String = ""
    @FocusState private var nameIsFocused: Bool
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: LBSpacing.xl) {
            // Name
            HStack(spacing: LBSpacing.l) {
                SpaceMark(icon: space.icon, colorHex: space.color, name: space.name, side: 40)
                TextField("Space name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .focused($nameIsFocused)
                    .onSubmit(commitName)
                    .onChange(of: nameIsFocused) { _, focused in if !focused { commitName() } }
                    .padding(.horizontal, LBSpacing.l)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous).fill(theme.raised.color))
                    .accessibilityLabel("Space name")
            }

            field("Color") {
                HStack(spacing: LBSpacing.m) {
                    ForEach(LifeboatModel.spacePalette, id: \.self) { hex in
                        ColorSwatch(hex: hex, isSelected: hex.caseInsensitiveCompare(space.color) == .orderedSame) {
                            Task { await model.run { try model.setSpaceColor(space.id, to: hex) } }
                        }
                    }
                }
            }

            field("Icon") {
                VStack(alignment: .leading, spacing: LBSpacing.m) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: LBSpacing.s), count: 10),
                              alignment: .leading, spacing: LBSpacing.s) {
                        ForEach(SymbolVocabulary.offered, id: \.self) { symbol in
                            IconChoice(symbol: symbol, isSelected: space.icon == "symbol:\(symbol)") {
                                Task { await model.run { try model.setSpaceIcon(space.id, to: "symbol:\(symbol)") } }
                            }
                        }
                    }
                    HStack(spacing: LBSpacing.m) {
                        TextField("Or an emoji", text: $emoji)
                            .textFieldStyle(.plain)
                            .font(type.row)
                            .frame(width: 96)
                            .padding(.horizontal, LBSpacing.m)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: LBRadius.tile, style: .continuous).fill(theme.raised.color))
                            .onSubmit(commitEmoji)
                            .accessibilityLabel("Emoji icon")
                        PillButton("No Icon") {
                            emoji = ""
                            Task { await model.run { try model.setSpaceIcon(space.id, to: nil) } }
                        }
                        .disabled(space.icon == nil)
                    }
                }
            }

            field("Home browser") {
                VStack(alignment: .leading, spacing: LBSpacing.m) {
                    Picker("Home browser", selection: Binding(
                        get: { space.homeBrowser },
                        set: { browser in Task { await model.run { try model.setSpaceHomeBrowser(space.id, to: browser) } } })) {
                        ForEach(browserChoices, id: \.id) { connection in
                            Text(connection.descriptor.displayName).tag(connection.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()

                    let choice = model.profileChoice(forSpace: space.id)
                    if choice.isOffered {
                        HStack(spacing: LBSpacing.m) {
                            Text("Profile").font(type.row).foregroundStyle(theme.textSecondary.color)
                            Picker("Profile", selection: Binding(
                                get: { choice.selected ?? "" },
                                set: { directory in
                                    Task { await model.run { try model.setSpaceProfile(space.id, to: directory.isEmpty ? nil : directory) } }
                                })) {
                                Text("The browser's last used profile").tag("")
                                ForEach(choice.profiles) { profile in
                                    Text(profile.name).tag(profile.directory)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if let note = choice.note {
                        Label(note, systemImage: "info.circle")
                            .font(type.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .accessibilityLabel(note)
                    }
                }
            }

            field("Archive tabs not viewed for") {
                Picker("Archive period", selection: Binding(
                    get: { space.archivePeriod },
                    set: { period in Task { await model.run { try model.setSpaceArchivePeriod(space.id, to: period) } } })) {
                    ForEach(ArchivePeriod.allCases, id: \.self) { period in
                        Text(SpaceEditorForm.title(of: period)).tag(period)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                // Takes the width it is given rather than its ideal width, so it never
                // pushes the form past the window's padding.
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)

            HStack {
                PillButton("Delete Space", systemName: "trash", kind: .destructive) {
                    Task {
                        await model.run { try await model.deleteSpace(space.id) }
                        onClose()
                    }
                }
                .accessibilityHint("Archives the Space's open tabs first. You can undo for 10 seconds.")
                Spacer()
                PillButton("Done", kind: .prominent) {
                    commitName()
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(LBSpacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.base.color)
        .onAppear {
            name = space.name
            if case .emoji(let value) = StoredIcon(space.icon) { emoji = value }
        }
        .onChange(of: space.name) { _, value in if !nameIsFocused { name = value } }
        .onExitCommand { onClose() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Edit Space \(space.name)")
    }

    /// Browsers a Space can live in: the ones installed on this Mac, plus the one it has now.
    private var browserChoices: [BrowserConnection] {
        model.connections.filter { ($0.hasDriver && $0.isInstalled) || $0.id == space.homeBrowser }
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != space.name else {
            if trimmed.isEmpty { name = space.name }
            return
        }
        Task { await model.run { try model.renameSpace(space.id, to: trimmed) } }
    }

    private func commitEmoji() {
        let trimmed = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return }
        emoji = String(first)
        Task { await model.run { try model.setSpaceIcon(space.id, to: String(first)) } }
    }

    static func title(of period: ArchivePeriod) -> String {
        switch period {
        case .hours12: return "12 hours"
        case .hours24: return "24 hours"
        case .days7: return "7 days"
        case .days30: return "30 days"
        case .never: return "Never"
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: LBSpacing.m) {
            Text(label).font(type.section).foregroundStyle(theme.textTertiary.color)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

private struct ColorSwatch: View {
    let hex: String
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.lbTheme) private var theme

    var body: some View {
        let color = RGB(hex: hex) ?? LifeboatTheme.neutralSpaceColor
        Button(action: action) {
            Circle().fill(color.color)
                .frame(width: 22, height: 22)
                .padding(3)
                .overlay(Circle().strokeBorder(isSelected ? theme.textPrimary.color : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ColorSwatch.name(of: hex))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// A name VoiceOver can say for a palette colour.
    static func name(of hex: String) -> String {
        let names = ["#3B82F6": "Blue", "#EF4444": "Red", "#F59E0B": "Amber", "#10B981": "Green",
                     "#8B5CF6": "Purple", "#EC4899": "Pink", "#14B8A6": "Teal", "#64748B": "Slate"]
        return names[hex.uppercased()] ?? "Color \(hex)"
    }
}

private struct IconChoice: View {
    let symbol: String
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.lbTheme) private var theme

    var body: some View {
        Button(action: action) {
            Image(systemName: SymbolVocabulary.systemName(for: symbol))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle((isSelected ? theme.onAccent : theme.textSecondary).color)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: LBRadius.tile, style: .continuous)
                    .fill(isSelected ? theme.accentFill.color : theme.hover.color))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(SymbolVocabulary.spokenName(for: symbol))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
