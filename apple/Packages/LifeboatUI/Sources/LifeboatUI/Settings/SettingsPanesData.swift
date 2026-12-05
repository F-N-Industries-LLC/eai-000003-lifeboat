import AppKit
import BrowserDriverKit
import BrowserDrivers
import LifeboatCore
import SwiftUI

// Archive, Backup, Extension Pairing, Features and About.

struct ArchivePane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }

    static let retentionChoices: [ArchiveRetention] = [.days(7), .days(30), .days(90), .days(365), .forever]

    var body: some View {
        Form {
            Section {
                Picker("Keep archived pages for", selection: Binding(get: { Self.days(model.settings.archiveRetention) }, set: { days in
                    context.attempt { try model.setArchiveRetention(days < 0 ? .forever : .days(days)) }
                })) {
                    ForEach(choices.map(Self.days), id: \.self) { days in
                        Text(Self.title(of: days < 0 ? .forever : .days(days))).tag(days)
                    }
                }
                Text("Each Space has its own period for archiving tabs you have not looked at; change it in Spaces.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Open the Archive") { model.showPanel(.archive) }
                    Button("Archive Idle Tabs Now") {
                        Task { await context.attempt { try await model.perform(CommandCatalog.ID.archiveRunCheck) } }
                    }
                    .disabled(!model.isEnabled(.autoArchive))
                }
            } header: {
                PaneHeader(title: "Archive", text: "Every closed tab is written here first, so nothing is ever lost.")
            }
            HandOffSection(context: context)
            Section("Clearing") {
                if let request = context.archiveClear {
                    VStack(alignment: .leading, spacing: 8) {
                        NoteLine(text: request.message, tone: .warning)
                        HStack {
                            Button("Cancel") { context.cancelClearArchive() }.keyboardShortcut(.cancelAction)
                            Button(request.confirmTitle, role: .destructive) { Task { await context.confirmClearArchive() } }
                        }
                    }
                } else {
                    HStack {
                        Text("Removes every archived page. This cannot be undone.")
                        Spacer()
                        Button("Clear the Archive…", role: .destructive) { Task { await context.requestClearArchive() } }
                            .disabled(!model.isEnabled(.autoArchive))
                    }
                }
            }
        }
    }

    private var choices: [ArchiveRetention] {
        let current = model.settings.archiveRetention
        return Self.retentionChoices.contains(current) ? Self.retentionChoices : Self.retentionChoices + [current]
    }

    /// A retention as a number for the picker: days, or -1 for forever.
    static func days(_ retention: ArchiveRetention) -> Double {
        if case .days(let days) = retention { return days }
        return -1
    }

    static func title(of retention: ArchiveRetention) -> String {
        switch retention {
        case .forever: return "Forever"
        case .days(let days):
            switch days {
            case 7: return "A week"
            case 365: return "A year"
            default: return days == days.rounded() ? "\(Int(days)) days" : "\(days) days"
            }
        }
    }
}

/// Tabs that only exist to start another app, such as a Zoom join link (X9 item 5).
private struct HandOffSection: View {
    let context: SettingsContext
    @State private var draft = ""
    private var model: LifeboatModel { context.model }

    var body: some View {
        Section("Hand-off tabs") {
            Toggle("Archive and close a tab that only starts another app, a minute after it opens", isOn: Binding(
                get: { model.settings.closeHandoffTabs },
                set: { on in context.attempt { try model.setCloseHandOffTabs(on) } }))
                .disabled(!model.isEnabled(.autoArchive))
            Text("Zoom join links (zoom.us/j/…) count already. Add the start of any other address that does this.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(model.handOffPatterns, id: \.self) { pattern in
                HStack {
                    Text(pattern).font(.system(size: 12, design: .monospaced))
                    Spacer()
                    Button("Remove") { context.attempt { try model.removeHandOffPattern(pattern) } }
                        .accessibilityLabel("Remove \(pattern)")
                }
            }
            HStack {
                TextField("meet.example.com/join/", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                    .accessibilityLabel("Address that starts another app")
                Button("Add", action: add)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .disabled(!model.settings.closeHandoffTabs)
        }
    }

    private func add() {
        let text = draft
        context.attempt { _ = try model.addHandOffPattern(text) }
        if context.problem == nil { draft = "" }
    }
}

struct BackupPane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }

    var body: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Export a backup")
                        Text("Spaces, favorites, pinned tabs, folders, rules and settings in one file, with the archive if you want.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Export…") { model.showPanel(.backupExport) }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Import a backup")
                        Text("From this Mac, another Mac, Windows or the browser extension. Merge or Replace, with a preview first.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Import…") { model.showPanel(.backupImport) }
                }
            } header: {
                PaneHeader(title: "Backup", text: nil)
            }
            .disabled(!model.isEnabled(.backup))
            Section("Daily backups") {
                Text("Lifeboat writes a backup of your data once a day and keeps the last 7. The archive is not included.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let backups = model.dailyBackups
                if backups.isEmpty {
                    Text("None yet.").foregroundStyle(.secondary)
                }
                ForEach(backups, id: \.self) { url in
                    HStack {
                        Image(systemName: "doc").foregroundStyle(.secondary)
                        Text(url.lastPathComponent)
                        Spacer()
                        Button("Show in Finder") { context.imports.reveal(url) }.buttonStyle(.link)
                        Button("Import…") { context.imports.openBackup(url) }
                    }
                }
            }
            Section("Other ways in") {
                HStack {
                    Text("Import from Arc")
                    Spacer()
                    Button("Import…") { model.showPanel(.arcImport) }.disabled(!model.isEnabled(.arcImport))
                }
                HStack {
                    Text("Import a bookmarks file")
                    Spacer()
                    Button("Import…") { model.showAuxiliaryPanel(.bookmarksImport) }.disabled(!model.isEnabled(.otherImports))
                }
                HStack {
                    Text("Import Spaces from the Search browser")
                    Spacer()
                    Button("Import…") { model.showAuxiliaryPanel(.searchSpacesImport) }.disabled(!model.isEnabled(.otherImports))
                }
            }
        }
    }
}

struct PairingPane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }

    var body: some View {
        let installer = context.system.nativeHost
        Form {
            Section {
                if !model.isEnabled(.pairing) {
                    NoteLine(text: "Pairing is switched off under Features. The extension works on its own meanwhile.", tone: .warning)
                }
                ForEach(model.pairing.requests) { request in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.question).font(.system(size: 13, weight: .medium))
                        HStack {
                            Button("Don't Pair") { context.attempt { try model.declinePairing(request.id) } }
                            Button("Pair") { context.attempt { try model.confirmPairing(request.id) } }.keyboardShortcut(.defaultAction)
                        }
                    }
                }
                ForEach(statusRows, id: \.id) { row in
                    HStack {
                        BrowserIcon(bundleIdentifier: row.bundleIdentifier, side: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name)
                            Text(row.status).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let pairID = row.pairID {
                            Button("Unpair") { Task { await model.unpair(pairID) } }
                        }
                    }
                }
                if let error = model.pairing.lastError { NoteLine(text: error, tone: .warning) }
            } header: {
                PaneHeader(title: "Extension Pairing",
                           text: "With the Lifeboat extension paired, changes in that browser arrive at once, and the sidebar gains Peek, Split View, Boosts and media controls. Either keeps working without the other.")
            }
            Section("Pairing files for Chromium browsers") {
                Text("Chrome-family browsers start Lifeboat's small pairing helper through a file in their own folder. It lets only the Lifeboat extension talk to the app.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(installer.rows) { row in
                    HStack {
                        Text(row.name)
                        Spacer()
                        Text(row.statusText).font(.caption).foregroundStyle(row.status == .installed ? .green : .secondary)
                    }
                }
                if let problem = installer.lastProblem { NoteLine(text: problem, tone: .warning) }
                HStack {
                    Spacer()
                    Button("Remove Pairing Files") { installer.remove() }
                    Button("Install Pairing Files") { installer.install() }.disabled(!model.isEnabled(.pairing))
                }
            }
        }
        .onAppear { installer.reload() }
    }

    private struct StatusRow {
        var id: String
        var name: String
        var bundleIdentifier: String
        var status: String
        var pairID: String?
    }

    private var statusRows: [StatusRow] {
        var rows: [StatusRow] = []
        for pair in model.pairing.knownPairs {
            let live = model.pairing.extensions.first { $0.pairID == pair.id }
            var status = live != nil ? "Paired and connected" : "Paired; not connected now"
            if let version = live?.extensionVersion { status += " · extension \(version)" }
            if let profile = pair.profileHint { status += " · \(profile)" }
            rows.append(StatusRow(id: pair.id, name: pair.browserName,
                                  bundleIdentifier: BrowserCatalogEntry.entry(for: pair.browser)?.bundleIdentifier ?? "",
                                  status: status, pairID: pair.id))
        }
        if rows.isEmpty {
            rows.append(StatusRow(id: "none", name: "No extension paired yet", bundleIdentifier: "",
                                  status: "Install the Lifeboat extension in your browser; it asks to pair the first time it finds the app.",
                                  pairID: nil))
        }
        return rows
    }
}

struct FeaturesPane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }

    var body: some View {
        Form {
            Section {
                ForEach(model.modules) { state in
                    Toggle(isOn: Binding(get: { state.isEnabled }, set: { on in
                        context.attempt { try model.setModule(state.module, enabled: on) }
                    })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(state.module.title)
                            Text(Self.detail(of: state.module)).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch)
                }
            } header: {
                PaneHeader(title: "Features",
                           text: "Every feature can be switched off. Its data is kept, its shortcuts stop, and the rest of Lifeboat carries on.")
            }
            if model.isEnabled(.boosts), !model.boosts.isEmpty {
                // Each Boost on its own (E6 requirement 4). They are made in the extension; a
                // paired browser applies a change at once.
                Section("Boosts") {
                    ForEach(model.boosts) { boost in
                        Toggle(isOn: Binding(get: { boost.enabled }, set: { on in
                            Task { await context.attempt { try await model.setBoostEnabled(boost.id, on) } }
                        })) {
                            Text(boost.site)
                        }
                        .toggleStyle(.switch)
                        .accessibilityLabel("Boost for \(boost.site)")
                    }
                }
            }
        }
    }

    static func detail(of module: FeatureModule) -> String {
        switch module {
        case .spaces: return "Named Spaces, each with its own pinned tabs, browser and window."
        case .sidebar: return "The sidebar with favorites, pinned tabs, folders and open tabs."
        case .miniWindow: return "Links from other apps open in a small window."
        case .routing: return "Rules that send links to a Space, browser or profile."
        case .commandBar: return "One shortcut to find any tab or page and run any action."
        case .quickKeys: return "Copy the address, copy a Markdown link, go back to the previous tab."
        case .autoArchive: return "Tabs you stopped using are archived and closed."
        case .arcImport: return "Bring your Arc sidebar into Lifeboat."
        case .backup: return "Export and import the backup file, and the daily backups."
        case .peek: return "Open a link over the page in a small preview. Needs the extension."
        case .splitView: return "Two tabs side by side. Needs the extension and Chrome."
        case .boosts: return "Your own colours, fonts and tweaks per site. Needs the extension."
        case .media: return "Play, pause and skip from the sidebar. Needs the extension."
        case .pairing: return "Pairing with the Lifeboat extension."
        case .recentTabs: return "Hold the modifier and repeat the key to walk back through recent tabs."
        case .multiSelect: return "Command-click and Shift-click to act on several tabs."
        case .otherImports: return "Import bookmarks files and Search's Spaces."
        case .openInBrowser: return "Open any tab or page in another browser or profile."
        case .guide: return "The getting-started checklist in the sidebar."
        case .diagnostics: return "A small log on this Mac, without addresses or titles, for reporting problems."
        }
    }
}

struct AboutPane: View {
    let context: SettingsContext

    var body: some View {
        VStack(spacing: LBSpacing.l) {
            Spacer().frame(height: 30)
            Image(nsImage: NSApp.applicationIconImage ?? NSImage(systemSymbolName: "lifepreserver", accessibilityDescription: nil)!)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("Lifeboat").font(.system(size: 24, weight: .semibold))
            Text("Version \(context.system.appVersion)").foregroundStyle(.secondary)
            Text("Spaces, pinned tabs, a command bar and a mini window on top of the browser you already use. Open source. No account, no telemetry: your data stays on this Mac.")
                .multilineTextAlignment(.center)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Show Lifeboat's Data in Finder") {
                    context.system.revealInFinder(context.model.store.documentURL)
                }
                Button("Check for Updates") { Task { await context.system.updates?.checkNow() } }
                    .disabled(context.system.updates == nil || context.system.updates?.state == .notSetUp)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
