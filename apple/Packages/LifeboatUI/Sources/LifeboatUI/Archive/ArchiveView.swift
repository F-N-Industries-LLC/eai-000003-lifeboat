import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The archive: every tab Lifeboat closed, newest first. Search it, filter it by Space, restore
/// an entry to where it came from, or clear it after confirming.
public struct ArchiveView: View {
    private let model: LifeboatModel
    private let increasedContrast: Bool?

    public init(model: LifeboatModel, increasedContrast: Bool? = nil) {
        self.model = model
        self.increasedContrast = increasedContrast
    }

    public var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false, increasedContrast: increasedContrast) {
            ArchiveBody(model: model)
                .environment(\.lbNow, model.store.clock)
        }
    }
}

private struct ArchiveBody: View {
    let model: LifeboatModel
    @State private var search = ""
    @FocusState private var searchIsFocused: Bool
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let panel = model.archivePanel
        VStack(spacing: 0) {
            // Search and Clear.
            HStack(spacing: LBSpacing.l) {
                HStack(spacing: LBSpacing.m) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.textTertiary.color).accessibilityHidden(true)
                    TextField("Search the archive", text: $search)
                        .textFieldStyle(.plain)
                        .font(type.row)
                        .foregroundStyle(theme.textPrimary.color)
                        .focused($searchIsFocused)
                        .onChange(of: search) { _, text in Task { await model.setArchiveSearch(text: text) } }
                        .accessibilityLabel("Search the archive")
                    if !search.isEmpty {
                        IconButton("xmark.circle.fill", label: "Clear search", side: 18) { search = "" }
                    }
                }
                .padding(.horizontal, LBSpacing.l)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous).fill(theme.well.color))

                PillButton("Clear Archive…", systemName: "trash", kind: .destructive) {
                    Task { await model.run { _ = try await model.requestClearArchive() } }
                }
                .disabled(panel.totalCount == 0)
                .accessibilityHint("Asks before removing every entry")
            }
            .padding(.horizontal, LBSpacing.xl)
            .padding(.top, LBSpacing.l)
            .padding(.bottom, LBSpacing.m)

            SpaceFilterBar(model: model, panel: panel)

            if let request = model.archiveClearRequest {
                ClearConfirmation(model: model, request: request)
            }
            if let error = panel.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(type.row).foregroundStyle(theme.danger.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LBSpacing.xl).padding(.bottom, LBSpacing.m)
            }
            Hairline()

            if panel.entries.isEmpty {
                EmptyState(systemName: panel.totalCount == 0 ? "archivebox" : "magnifyingglass",
                           title: panel.totalCount == 0 ? "The archive is empty" : "No entries match",
                           message: panel.totalCount == 0
                               ? "Tabs that close themselves, tabs you close and tabs removed by Clear are kept here."
                               : "Try other words, or another Space.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ArchiveList(model: model, panel: panel)
            }

            Hairline()
            HStack {
                Text(ArchiveBody.summary(panel))
                    .font(type.caption).foregroundStyle(theme.textTertiary.color)
                Spacer()
                Text(ArchiveBody.retention(model.settings.archiveRetention))
                    .font(type.caption).foregroundStyle(theme.textTertiary.color)
            }
            .padding(.horizontal, LBSpacing.xl)
            .frame(height: 30)
        }
        .frame(minWidth: 520, minHeight: 360)
        .background(theme.window.color)
        .task {
            search = model.archivePanel.text
            await model.reloadArchive()
            searchIsFocused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Archive")
    }

    static func summary(_ panel: ArchivePanelState) -> String {
        if panel.matchCount == panel.totalCount {
            return panel.totalCount == 1 ? "1 entry" : "\(panel.totalCount) entries"
        }
        return "\(panel.matchCount) of \(panel.totalCount) entries"
    }

    static func retention(_ retention: ArchiveRetention) -> String {
        switch retention {
        case .forever: return "Entries are kept forever"
        case .days(let days):
            let whole = Int(days.rounded())
            return "Entries are kept for \(whole) \(whole == 1 ? "day" : "days")"
        }
    }
}

/// "All", then one chip per Space that has entries, with counts.
struct SpaceFilterBar: View {
    let model: LifeboatModel
    let panel: ArchivePanelState

    /// The chips in a steady order: the Spaces as the sidebar lists them, then Spaces that no
    /// longer exist by name, then "No Space".
    static func ordered(_ facets: [ArchiveSpaceFacet], spaces: [Space]) -> [ArchiveSpaceFacet] {
        let position = Dictionary(spaces.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func key(_ facet: ArchiveSpaceFacet) -> (Int, Int, String) {
            guard let id = facet.spaceId else { return (2, 0, "") }
            if let index = position[id] { return (0, index, "") }
            return (1, 0, (facet.spaceName ?? "").lowercased())
        }
        return facets.sorted { key($0) < key($1) }
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: LBSpacing.s) {
                FilterChip(title: "All", count: panel.totalCount, colorHex: nil, isSelected: panel.space == .all) {
                    Task { await model.setArchiveSearch(space: .all) }
                }
                ForEach(SpaceFilterBar.ordered(panel.facets, spaces: model.spaces)) { facet in
                    let filter: ArchiveSpaceFilter = facet.spaceId.map { .space($0) } ?? .noSpace
                    FilterChip(title: facet.spaceName ?? "No Space", count: facet.count,
                               colorHex: facet.spaceId.flatMap { id in model.spaces.first { $0.id == id }?.color },
                               isSelected: panel.space == filter) {
                        Task { await model.setArchiveSearch(space: filter) }
                    }
                }
            }
            .padding(.horizontal, LBSpacing.xl)
            .padding(.bottom, LBSpacing.l)
        }
        .scrollIndicators(.never)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter by Space")
    }
}

private struct FilterChip: View {
    let title: String
    let count: Int
    let colorHex: String?
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        Button(action: action) {
            HStack(spacing: LBSpacing.s) {
                if let colorHex, let color = RGB(hex: colorHex) {
                    Circle().fill(color.color).frame(width: 8, height: 8)
                }
                Text(title).font(type.caption.weight(.medium))
                Text("\(count)").font(type.caption).opacity(0.6)
            }
            .foregroundStyle((isSelected ? theme.window : theme.textSecondary).color)
            .padding(.horizontal, LBSpacing.l)
            .frame(height: 24)
            .background(Capsule(style: .continuous).fill(isSelected ? theme.textPrimary.color : theme.well.color))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) \(count == 1 ? "entry" : "entries")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Clearing the archive asks first (F8 requirement 9): the count, the consequence, two buttons.
private struct ClearConfirmation: View {
    let model: LifeboatModel
    let request: ArchiveClearRequest
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        HStack(spacing: LBSpacing.l) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.danger.color)
                .accessibilityHidden(true)
            Text(request.message).font(type.row).foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: LBSpacing.m)
            PillButton("Cancel") { model.cancelClearArchive() }
                .keyboardShortcut(.cancelAction)
            PillButton(request.confirmTitle, kind: .destructive) {
                Task { await model.run { _ = try await model.confirmClearArchive(request) } }
            }
        }
        .padding(LBSpacing.l)
        .background(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous).fill(theme.danger.color(opacity: 0.08)))
        .overlay(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous)
            .strokeBorder(theme.danger.color(opacity: 0.35), lineWidth: 1))
        .padding(.horizontal, LBSpacing.xl)
        .padding(.bottom, LBSpacing.l)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Confirm clearing the archive")
    }
}

private struct ArchiveList: View {
    let model: LifeboatModel
    let panel: ArchivePanelState
    @Environment(\.lbNow) private var now

    var body: some View {
        let moment = now()
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(panel.entries) { entry in
                    ArchiveRow(model: model, entry: entry, now: moment)
                        .frame(height: 46)
                }
                if panel.hasMore {
                    PillButton("Show More") { Task { await model.loadMoreArchive() } }
                        .padding(.vertical, LBSpacing.l)
                }
            }
            .padding(.vertical, LBSpacing.s)
        }
    }
}

private struct ArchiveRow: View {
    let model: LifeboatModel
    let entry: ArchiveEntry
    let now: Date
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let space = entry.spaceId.flatMap { id in model.spaces.first { $0.id == id } }
        HStack(spacing: LBSpacing.l) {
            SiteIcon(title: entry.title, url: entry.url, side: 24)
                .environment(\.lbTheme, theme.tinted(by: space?.color))
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title.isEmpty ? entry.url : entry.title)
                    .font(type.row).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                Text(ArchiveText.shortAddress(entry.url))
                    .font(type.caption).foregroundStyle(theme.textTertiary.color).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: LBSpacing.m)
            if isHovered {
                PillButton("Restore", systemName: "arrow.uturn.backward") { restore() }
            } else {
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(spacing: LBSpacing.xs) {
                        if let color = (space?.color).flatMap(RGB.init(hex:)) {
                            Circle().fill(color.color).frame(width: 7, height: 7)
                        }
                        Text(entry.spaceName ?? space?.name ?? "No Space")
                            .font(type.caption).foregroundStyle(theme.textSecondary.color)
                    }
                    Text("\(ArchiveText.reason(entry.reason)) · \(ArchiveText.ago(entry.closedAt, now: now))")
                        .font(type.caption).foregroundStyle(theme.textTertiary.color)
                }
            }
        }
        .padding(.horizontal, LBSpacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous).fill(isHovered ? theme.well.color : .clear))
        .padding(.horizontal, LBSpacing.m)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { restore() }
        .contextMenu {
            Button("Restore") { restore() }
            // Build document X3: an archive entry opens in any other connected browser from its menu.
            OpenWithMenu(model: model, subject: ArchiveRowActions.subject(entry)) { target in
                Task { await ArchiveRowActions.open(entry, with: target, model: model) }
            }
            Button("Remove from Archive", role: .destructive) {
                Task { await model.run { try await model.removeArchiveEntry(entry.id) } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(space: space))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Restores the page to its Space")
        .accessibilityAction { restore() }
        .accessibilityActions {
            ForEach(ArchiveRowActions.choices(entry, model: model)) { choice in
                Button(choice.accessibilityLabel) {
                    Task { await ArchiveRowActions.open(entry, with: choice.target, model: model) }
                }
            }
        }
        .accessibilityAction(named: "Remove from archive") {
            Task { await model.run { try await model.removeArchiveEntry(entry.id) } }
        }
    }

    private func restore() {
        Task { await model.run { _ = try await model.restoreArchiveEntry(entry.id) } }
    }

    private func accessibilityLabel(space: Space?) -> String {
        let name = entry.spaceName ?? space?.name ?? "no Space"
        return "\(entry.title.isEmpty ? entry.url : entry.title), \(name), \(ArchiveText.reason(entry.reason)) \(ArchiveText.ago(entry.closedAt, now: now))"
    }
}

/// How the archive puts things into words. Plain functions, so they are tested without a view.
enum ArchiveText {
    nonisolated static func reason(_ reason: ArchiveReason) -> String {
        switch reason {
        case .auto: return "Archived"
        case .manual: return "Closed"
        case .clear: return "Cleared"
        case .spaceDeleted: return "Space deleted"
        case .miniWindow: return "Mini window"
        }
    }

    /// "4 minutes ago", "3 hours ago", "yesterday", "5 days ago".
    nonisolated static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) \(minutes == 1 ? "minute" : "minutes") ago" }
        let hours = Int(seconds / 3600)
        if hours < 24 { return "\(hours) \(hours == 1 ? "hour" : "hours") ago" }
        let days = Int(seconds / 86_400)
        if days == 1 { return "yesterday" }
        return "\(days) days ago"
    }

    /// The address without its scheme and without a trailing slash.
    nonisolated static func shortAddress(_ address: String) -> String {
        var text = address
        for scheme in ["https://", "http://"] where text.hasPrefix(scheme) {
            text.removeFirst(scheme.count)
            break
        }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }
}

/// What an archive row's menu offers besides Restore: opening the entry's page in another
/// connected browser, a profile or a mini window (build document X3). The entry stays in the
/// archive, as it does when opened from the command bar's Open With.
@MainActor
enum ArchiveRowActions {
    static func subject(_ entry: ArchiveEntry) -> OpenWithSubject { .archiveEntry(entry.id) }

    /// The places offered, empty when the feature is off.
    static func choices(_ entry: ArchiveEntry, model: LifeboatModel) -> [OpenWithChoice] {
        guard model.isEnabled(.openInBrowser) else { return [] }
        return model.openWithChoices(for: subject(entry))
    }

    static func open(_ entry: ArchiveEntry, with target: OpenWithTarget, model: LifeboatModel) async {
        await model.run { _ = try await model.open(subject(entry), with: target) }
    }
}
