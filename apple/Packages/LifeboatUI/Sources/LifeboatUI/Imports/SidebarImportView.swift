import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The bookmarks HTML and search-spaces import window (build document X2). Same preview, the
/// same no-duplicates rule and the same nothing-changes-on-failure rule as Arc import.
public struct SidebarImportView: View {
    let model: LifeboatModel
    let imports: ImportCoordinator
    let kind: SidebarImportKind

    public init(model: LifeboatModel, imports: ImportCoordinator, kind: SidebarImportKind) {
        self.model = model
        self.imports = imports
        self.kind = kind
    }

    public static let size = NSSize(width: 620, height: 560)

    public var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            switch model.sidebarImport {
            case .idle:
                chooser
            case .preview(let preview):
                SidebarImportPreviewScreen(preview: preview, model: model, imports: imports)
            case .finished(let summary):
                ImportSummaryScreen(symbol: "checkmark.circle", title: "Import finished", headline: summary.headline,
                                    notImported: summary.notImported,
                                    note: summary.alreadyPresent > 0
                                        ? "\(summary.alreadyPresent) items were already in Lifeboat and were left as they are." : nil) {
                    imports.closeSidebarImport()
                }
            case .failed(let message, _):
                ImportFailedScreen(title: "The file could not be imported", message: message,
                                   chooseTitle: "Choose Another File…", choose: choose, close: { imports.closeSidebarImport() })
            }
        }
    }

    private func choose() {
        Task {
            switch kind {
            case .bookmarks: await imports.chooseBookmarksFile()
            case .searchSpaces: await imports.chooseSearchSpacesFile()
            }
        }
    }

    @ViewBuilder private var chooser: some View {
        switch kind {
        case .bookmarks:
            WizardScaffold(symbol: "book", title: "Import bookmarks",
                           subtitle: "A bookmarks file exported from Chrome, Safari, Firefox or any other browser.") {
                VStack(alignment: .leading, spacing: LBSpacing.l) {
                    Picker("Into the Space", selection: Binding(get: { imports.bookmarksTarget ?? model.activeSpaceID ?? "" },
                                                                set: { imports.bookmarksTarget = $0 })) {
                        ForEach(model.spaces) { space in Text(space.name).tag(space.id) }
                    }
                    .fixedSize()
                    NoteLine(text: "Folders become folders and bookmarks become pinned tabs, three folder levels deep at most. Bookmarks already pinned in that Space are left out.")
                    NoteLine(text: "Nothing is added until you have seen a preview.")
                }
                .padding(.horizontal, LBSpacing.xxl)
                .padding(.top, LBSpacing.s)
            } footer: {
                Button("Cancel") { imports.closeSidebarImport() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose File…", action: choose).keyboardShortcut(.defaultAction).disabled(imports.isBusy || model.spaces.isEmpty)
            }
        case .searchSpaces:
            WizardScaffold(symbol: "square.stack.3d.up", title: "Import Spaces from Search",
                           subtitle: "The Spaces export of the Search browser: its Spaces, folders, pinned tabs and favorites.") {
                VStack(alignment: .leading, spacing: LBSpacing.l) {
                    NoteLine(text: "Nothing is added until you have seen a preview.")
                }
                .padding(.horizontal, LBSpacing.xxl)
                .padding(.top, LBSpacing.s)
            } footer: {
                Button("Cancel") { imports.closeSidebarImport() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose File…", action: choose).keyboardShortcut(.defaultAction).disabled(imports.isBusy)
            }
        }
    }
}

private struct SidebarImportPreviewScreen: View {
    let preview: SidebarImportPreview
    let model: LifeboatModel
    let imports: ImportCoordinator

    var body: some View {
        WizardScaffold(symbol: preview.kind == .bookmarks ? "book" : "square.stack.3d.up", title: preview.headline,
                       subtitle: preview.fileURL.lastPathComponent) {
            ScrollView {
                VStack(alignment: .leading, spacing: LBSpacing.l) {
                    if preview.kind == .bookmarks {
                        Picker("Into the Space", selection: Binding(get: { preview.targetSpace ?? "" },
                                                                    set: { model.setImportTargetSpace($0) })) {
                            ForEach(model.spaces) { space in Text(space.name).tag(space.id) }
                        }
                        .fixedSize()
                    } else {
                        BoxedGroup {
                            ForEach(Array(preview.spaces.enumerated()), id: \.element.id) { offset, choice in
                                if offset > 0 { Divider().padding(.leading, 44) }
                                ImportSpaceRow(choice: choice, model: model,
                                               setIncluded: { model.setImportSpaceIncluded(choice.id, $0) },
                                               setHome: { model.setImportSpaceHomeBrowser(choice.id, $0) },
                                               setProfile: { model.setImportSpaceProfile(choice.id, directory: $0) },
                                               useSuggestion: { model.useSuggestedImportProfile(choice.id) })
                            }
                        }
                    }
                    willAddLine
                    if let note = preview.nothingNewNote { NoteLine(text: note, tone: .warning) }
                    let skipped = skippedLines
                    if !skipped.isEmpty {
                        VStack(alignment: .leading, spacing: LBSpacing.xs) {
                            Text("Not imported").font(.system(size: 12, weight: .semibold))
                            ForEach(skipped, id: \.self) { NoteLine(text: $0) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LBSpacing.xxl)
                .padding(.bottom, LBSpacing.l)
            }
        } footer: {
            Button("Cancel") { imports.closeSidebarImport() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button("Import") { Task { await imports.confirmSidebarImport() } }
                .keyboardShortcut(.defaultAction)
                .disabled(!preview.canImport)
        }
    }

    private var willAddLine: some View {
        var parts: [String] = []
        let add = preview.willAdd
        if add.spaces > 0 { parts.append(ImportWords.plural(add.spaces, "Space", "Spaces")) }
        parts.append(ImportWords.plural(add.pinnedTabs, "pinned tab", "pinned tabs"))
        if add.folders > 0 { parts.append(ImportWords.plural(add.folders, "folder", "folders")) }
        if add.favorites > 0 { parts.append(ImportWords.plural(add.favorites, "favorite", "favorites")) }
        var text = "Will add " + parts.joined(separator: ", ") + "."
        if preview.alreadyPresent > 0 { text += " \(preview.alreadyPresent) are already in Lifeboat." }
        return NoteLine(text: text)
    }

    private var skippedLines: [String] {
        var lines: [String] = []
        let skipped = preview.skipped
        switch preview.kind {
        case .bookmarks:
            if skipped.duplicates > 0 { lines.append(ImportWords.plural(skipped.duplicates, "duplicate", "duplicates")) }
            if skipped.other > 0 { lines.append(ImportWords.plural(skipped.other, "link that is not a web page", "links that are not web pages")) }
        case .searchSpaces:
            if skipped.unpinnedTabs > 0 { lines.append(ImportWords.plural(skipped.unpinnedTabs, "open tab", "open tabs")) }
            if skipped.duplicates > 0 { lines.append(ImportWords.plural(skipped.duplicates, "duplicate", "duplicates")) }
            if skipped.other > 0 { lines.append(ImportWords.plural(skipped.other, "other item", "other items")) }
        }
        return lines
    }
}
