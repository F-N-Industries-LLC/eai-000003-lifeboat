import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The Arc import window (F2 and build document X1): the file Lifeboat found or one the user
/// chose, the quit-Arc question with Import Anyway, the preview with counts, a tick and a home
/// browser for each Space and its Arc profile, the summary of what could not be imported, and
/// failure messages that name the part of the file that failed.
public struct ArcImportView: View {
    let model: LifeboatModel
    let imports: ImportCoordinator

    public init(model: LifeboatModel, imports: ImportCoordinator) {
        self.model = model
        self.imports = imports
    }

    public static let size = NSSize(width: 640, height: 600)

    public var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            content
                .task { await imports.startArcImport() }
                // Opened again while the window was still up: start again from Arc's own file.
                .onChange(of: model.arcImport) { _, state in
                    if case .idle = state { Task { await imports.startArcImport() } }
                }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.arcImport {
        case .idle:
            ArcChooseFile(imports: imports, model: model)
        case .arcIsRunning:
            ArcIsRunning(imports: imports)
        case .preview(let preview):
            ArcPreview(preview: preview, model: model, imports: imports)
        case .finished(let summary):
            ImportSummaryScreen(symbol: "checkmark.circle", title: "Arc import finished", headline: summary.headline,
                                notImported: summary.notImported,
                                note: summary.alreadyPresent > 0
                                    ? "\(summary.alreadyPresent) items were already in Lifeboat and were left as they are." : nil) {
                imports.closeArcImport()
            }
        case .failed(let message, _):
            ImportFailedScreen(title: "The Arc sidebar could not be imported", message: message,
                               chooseTitle: "Choose Another File…", choose: { Task { await imports.chooseArcFile() } },
                               close: { imports.closeArcImport() })
        }
    }
}

private struct ArcChooseFile: View {
    let imports: ImportCoordinator
    let model: LifeboatModel

    var body: some View {
        WizardScaffold(symbol: "square.and.arrow.down.on.square", title: "Import from Arc",
                       subtitle: "Bring your Spaces, folders, pinned tabs and favorites into Lifeboat.") {
            VStack(alignment: .leading, spacing: LBSpacing.l) {
                NoteLine(text: model.arcSidebarIsAvailable
                         ? "Lifeboat found Arc's sidebar on this Mac."
                         : "Lifeboat did not find Arc's sidebar on this Mac. If you have the file from another Mac, choose it.")
                NoteLine(text: "Nothing is added until you have seen a preview. Arc's file is only read, never changed.")
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, LBSpacing.s)
        } footer: {
            Button("Cancel") { imports.closeArcImport() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            if model.arcSidebarIsAvailable {
                Button("Choose File…") { Task { await imports.chooseArcFile() } }
                Button("Read Arc's Sidebar") { Task { _ = await model.beginArcImport(from: .arcLibrary) } }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Choose File…") { Task { await imports.chooseArcFile() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(imports.isBusy)
            }
        }
    }
}

private struct ArcIsRunning: View {
    let imports: ImportCoordinator

    var body: some View {
        WizardScaffold(symbol: "exclamationmark.triangle", title: "Quit Arc first",
                       subtitle: ArcImportPreview.arcIsRunningMessage) {
            VStack(alignment: .leading, spacing: LBSpacing.l) {
                NoteLine(text: "Quitting lets Arc finish saving its sidebar, so the copy Lifeboat reads is exact.")
                if let problem = imports.quitProblem {
                    NoteLine(text: problem, tone: .warning)
                }
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, LBSpacing.s)
        } footer: {
            Button("Cancel") { imports.closeArcImport() }
                .keyboardShortcut(.cancelAction)
            Button("Check Again") { Task { await imports.checkArcAgain() } }
            Spacer()
            Button("Import Anyway") { Task { await imports.importArcAnyway() } }
            Button("Quit Arc and Import") { Task { await imports.quitArcAndImport() } }
                .keyboardShortcut(.defaultAction)
                .disabled(imports.isBusy)
        }
    }
}

private struct ArcPreview: View {
    let preview: ArcImportPreview
    let model: LifeboatModel
    let imports: ImportCoordinator

    var body: some View {
        WizardScaffold(symbol: "square.and.arrow.down.on.square", title: preview.headline,
                       subtitle: ImportWords.countsLine(preview.counts) + " · " + preview.fileURL.lastPathComponent) {
            ScrollView {
                VStack(alignment: .leading, spacing: LBSpacing.l) {
                    if let stale = preview.staleNote { NoteLine(text: stale, tone: .warning) }
                    BoxedGroup {
                        ForEach(Array(preview.spaces.enumerated()), id: \.element.id) { offset, choice in
                            if offset > 0 { Divider().padding(.leading, 44) }
                            ImportSpaceRow(choice: choice, model: model,
                                           setIncluded: { model.setArcSpaceIncluded(choice.id, $0) },
                                           setHome: { model.setArcSpaceHomeBrowser(choice.id, $0) },
                                           setProfile: { model.setArcSpaceProfile(choice.id, directory: $0) },
                                           useSuggestion: { model.useSuggestedArcProfile(choice.id) })
                        }
                    }
                    let skipped = ImportWords.skippedLines(preview.skipped)
                    if !skipped.isEmpty {
                        VStack(alignment: .leading, spacing: LBSpacing.xs) {
                            Text("Not imported").font(.system(size: 12, weight: .semibold))
                            ForEach(skipped, id: \.self) { NoteLine(text: $0) }
                        }
                    }
                    NoteLine(text: "Imported pinned tabs and favorites appear closed. Nothing opens until you click it.")
                }
                .padding(.horizontal, LBSpacing.xxl)
                .padding(.bottom, LBSpacing.l)
            }
        } footer: {
            Button("Cancel") { imports.closeArcImport() }
                .keyboardShortcut(.cancelAction)
            Button("Choose Another File…") { Task { await imports.chooseArcFile() } }
            Spacer()
            Button("Import") { Task { await imports.confirmArcImport() } }
                .keyboardShortcut(.defaultAction)
                .disabled(!preview.canImport)
        }
    }
}

/// One Space of a file in a preview: tick, mark, counts, its profile in the file, the home
/// browser and, for a Chromium browser, the profile it opens in.
struct ImportSpaceRow: View {
    let choice: ArcSpaceChoice
    let model: LifeboatModel
    let setIncluded: (Bool) -> Void
    let setHome: (BrowserID) -> Void
    let setProfile: (String?) -> Void
    let useSuggestion: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: LBSpacing.l) {
            Toggle("Import \(choice.name)", isOn: Binding(get: { choice.isIncluded }, set: { setIncluded($0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .padding(.top, 3)
            SpaceMark(icon: choice.icon, colorHex: choice.color, name: choice.name, side: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: LBSpacing.s) {
                    Text(choice.name).font(.system(size: 13, weight: .medium))
                    if choice.alreadyExists {
                        Text("Already in Lifeboat: new items are added to it").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                if let note = choice.noteText { NoteLine(text: note, tone: .warning) }
                if choice.isIncluded {
                    HStack(spacing: LBSpacing.m) {
                        Picker("Opens in", selection: Binding(get: { choice.homeBrowser }, set: { setHome($0) })) {
                            ForEach(browserChoices, id: \.id) { connection in
                                Text(connection.descriptor.displayName).tag(connection.id)
                            }
                        }
                        .fixedSize()
                        let profiles = model.profileChoice(forBrowser: choice.homeBrowser)
                        if profiles.isOffered, !profiles.profiles.isEmpty {
                            Picker("Profile", selection: Binding(get: { choice.profile ?? "" },
                                                                 set: { setProfile($0.isEmpty ? nil : $0) })) {
                                Text("Last used").tag("")
                                ForEach(profiles.profiles) { profile in Text(profile.name).tag(profile.directory) }
                            }
                            .fixedSize()
                        }
                    }
                    .font(.system(size: 12))
                    if let suggestion = choice.suggestedProfile, choice.profile != suggestion.directory {
                        Button(suggestion.title) { useSuggestion() }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LBSpacing.l)
        .padding(.vertical, LBSpacing.m)
        .opacity(choice.isIncluded ? 1 : 0.6)
    }

    private var browserChoices: [BrowserConnection] {
        let connected = model.connections.filter { $0.isConnected && $0.hasDriver }
        if connected.contains(where: { $0.id == choice.homeBrowser }) { return connected }
        return connected + model.connections.filter { $0.id == choice.homeBrowser }
    }

    private var detail: String {
        var parts: [String] = []
        parts.append(ImportWords.plural(choice.pinnedTabs, "pinned tab", "pinned tabs"))
        if choice.folders > 0 { parts.append(ImportWords.plural(choice.folders, "folder", "folders")) }
        if let profile = choice.sourceProfile { parts.append("Arc profile “\(profile)”") }
        return parts.joined(separator: " · ")
    }
}

/// Words shared by the import windows.
enum ImportWords {
    static func plural(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }

    /// "2 folders, 9 favorites".
    static func countsLine(_ counts: ArcImportCounts) -> String {
        var parts = [ImportWords.plural(counts.folders, "folder", "folders")]
        parts.append(ImportWords.plural(counts.favorites, "favorite", "favorites"))
        return parts.joined(separator: ", ")
    }

    /// What a preview will leave out, one line per kind.
    static func skippedLines(_ skipped: ArcSkippedCounts) -> [String] {
        var lines: [String] = []
        func add(_ count: Int, _ one: String, _ many: String) {
            if count > 0 { lines.append(ImportWords.plural(count, one, many)) }
        }
        add(skipped.unpinnedTabs, "unpinned tab", "unpinned tabs")
        add(skipped.easels, "Easel", "Easels")
        add(skipped.boosts, "Boost", "Boosts")
        add(skipped.splitViews, "split view", "split views")
        add(skipped.duplicates, "duplicate", "duplicates")
        add(skipped.orphans, "stray item", "stray items")
        add(skipped.other, "other item", "other items")
        return lines
    }
}

/// The last screen of an import: what was added and what was not.
struct ImportSummaryScreen: View {
    let symbol: String
    let title: String
    let headline: String
    let notImported: [String]
    let note: String?
    let done: () -> Void

    var body: some View {
        WizardScaffold(symbol: symbol, title: title, subtitle: headline) {
            ScrollView {
                VStack(alignment: .leading, spacing: LBSpacing.m) {
                    if !notImported.isEmpty {
                        Text("What could not be imported").font(.system(size: 12, weight: .semibold))
                        ForEach(notImported, id: \.self) { NoteLine(text: $0) }
                    } else {
                        NoteLine(text: "Everything in the file was imported.", tone: .success)
                    }
                    if let note { NoteLine(text: note) }
                    NoteLine(text: "Undo in the Edit menu takes the whole import back.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LBSpacing.xxl)
            }
        } footer: {
            Spacer()
            Button("Done", action: done).keyboardShortcut(.defaultAction)
        }
    }
}

/// An import that failed: the message names the part, and nothing was changed.
struct ImportFailedScreen: View {
    let title: String
    let message: String
    let chooseTitle: String
    let choose: () -> Void
    let close: () -> Void

    var body: some View {
        WizardScaffold(symbol: "xmark.octagon", title: title, subtitle: nil) {
            VStack(alignment: .leading, spacing: LBSpacing.m) {
                NoteLine(text: message, tone: .problem)
                NoteLine(text: "Nothing in Lifeboat was changed.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, LBSpacing.s)
        } footer: {
            Button("Close", action: close).keyboardShortcut(.cancelAction)
            Spacer()
            Button(chooseTitle, action: choose).keyboardShortcut(.defaultAction)
        }
    }
}
