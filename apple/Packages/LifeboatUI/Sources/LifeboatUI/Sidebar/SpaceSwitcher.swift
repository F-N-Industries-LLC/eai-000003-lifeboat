import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The row of Space marks at the bottom of the sidebar. A click switches; the menu of a mark
/// edits, reorders and deletes; the plus makes a new Space.
struct SpaceSwitcherBar: View {
    let state: SidebarViewState
    @Environment(\.lbTheme) private var theme

    var body: some View {
        let model = state.model
        VStack(spacing: 0) {
            Hairline().opacity(0.6)
            HStack(spacing: LBSpacing.xs) {
                ScrollView(.horizontal) {
                    HStack(spacing: LBSpacing.s) {
                        ForEach(Array(model.spaces.enumerated()), id: \.element.id) { index, space in
                            SpaceChip(space: space, index: index, state: state)
                        }
                    }
                    .padding(.horizontal, LBSpacing.l)
                    .padding(.vertical, LBSpacing.s)
                }
                .scrollIndicators(.never)
                IconButton("plus", label: "New Space", side: 24) {
                    Task { await model.run { try await model.perform(CommandCatalog.ID.spaceNew) } }
                }
                .padding(.trailing, LBSpacing.m)
            }
            .frame(height: 40)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spaces")
    }
}

private struct SpaceChip: View {
    let space: Space
    let index: Int
    let state: SidebarViewState
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme

    var body: some View {
        let model = state.model
        let isActive = space.id == model.activeSpaceID
        SpaceMark(icon: space.icon, colorHex: space.color, name: space.name, side: 24, isProminent: isActive)
            .padding(3)
            .background(Circle().strokeBorder(isActive ? theme.textPrimary.color(opacity: theme.isHighContrast ? 0.9 : 0.28) : .clear,
                                              lineWidth: 1.5))
            .scaleEffect(isHovered && !isActive ? 1.08 : 1)
            .contentShape(Circle())
            .onHover { isHovered = $0 }
            .onTapGesture { Task { await model.run { try await model.activateSpace(space.id) } } }
            .contextMenu {
                Button("Edit Space…") {
                    Task { await model.run { try await model.perform(CommandCatalog.ID.spaceEdit, context: CommandContext(space: space.id)) } }
                }
                Divider()
                Button("Move Left") { Task { await model.run { try model.moveSpace(space.id, toIndex: index - 1) } } }
                    .disabled(index == 0)
                Button("Move Right") { Task { await model.run { try model.moveSpace(space.id, toIndex: index + 1) } } }
                    .disabled(index >= model.spaces.count - 1)
                Divider()
                Button("Delete Space", role: .destructive) {
                    Task { await model.run { try await model.deleteSpace(space.id) } }
                }
            }
            .help(index < 9 ? "\(space.name)  ⌃\(index + 1)" : space.name)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(space.name), Space \(index + 1) of \(model.spaces.count)")
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { Task { await model.run { try await model.activateSpace(space.id) } } }
            .accessibilityAction(named: "Edit Space") {
                Task { await model.run { try await model.perform(CommandCatalog.ID.spaceEdit, context: CommandContext(space: space.id)) } }
            }
            .accessibilityAction(named: "Move left") { Task { await model.run { try model.moveSpace(space.id, toIndex: index - 1) } } }
            .accessibilityAction(named: "Move right") { Task { await model.run { try model.moveSpace(space.id, toIndex: index + 1) } } }
            .accessibilityAction(named: "Delete Space") { Task { await model.run { try await model.deleteSpace(space.id) } } }
    }
}

/// What is playing in paired browsers, with its controls. Shown only while a paired extension
/// reports something; without one the strip is absent.
struct MediaStrip: View {
    let model: LifeboatModel
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        if model.isEnabled(.media), !model.mediaPlayers.isEmpty {
            VStack(spacing: LBSpacing.xs) {
                ForEach(model.mediaPlayers) { player in
                    HStack(spacing: LBSpacing.s) {
                        IconButton(player.isPlaying ? "pause.fill" : "play.fill",
                                   label: player.isPlaying ? "Pause" : "Play", side: 24) {
                            Task { await model.run { try await model.controlMedia(player.id, .toggle) } }
                        }
                        Button {
                            Task { await model.run { try await model.jumpToMedia(player.id) } }
                        } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(player.title).font(type.row).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                                if let artist = player.artist, !artist.isEmpty {
                                    Text(artist).font(type.caption).foregroundStyle(theme.textTertiary.color).lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(player.title)\(player.artist.map { ", \($0)" } ?? "")")
                        .accessibilityHint("Jumps to the tab that is playing")
                        if player.hasNext {
                            IconButton("forward.fill", label: "Next track", side: 22) {
                                Task { await model.run { try await model.controlMedia(player.id, .next) } }
                            }
                        }
                        IconButton(player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   label: player.isMuted ? "Unmute" : "Mute", side: 22) {
                            Task { await model.run { try await model.controlMedia(player.id, player.isMuted ? .unmute : .mute) } }
                        }
                    }
                    .padding(.horizontal, LBSpacing.m)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous).fill(theme.raised.color))
                }
            }
            .padding(.horizontal, LBSpacing.m)
            .padding(.bottom, LBSpacing.m)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Now playing")
        }
    }
}
