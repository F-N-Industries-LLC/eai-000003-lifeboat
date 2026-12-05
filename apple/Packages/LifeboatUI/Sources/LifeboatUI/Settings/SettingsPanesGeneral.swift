import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

// General, Browsers, Spaces, Sidebar and Mini Window.

struct GeneralPane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: Binding(get: { model.settings.appearance },
                                                        set: { value in context.attempt { try model.setAppearance(value) } })) {
                    Text("Match the system").tag(Appearance.system)
                    Text("Light").tag(Appearance.light)
                    Text("Dark").tag(Appearance.dark)
                }
                Toggle("Show Lifeboat in the Dock", isOn: Binding(get: { !model.setup.hidesDockIcon },
                                                                  set: { model.setHidesDockIcon(!$0) }))
                Text("Lifeboat is always in the menu bar. Without the Dock icon, the life ring there opens everything.")
                    .font(.caption).foregroundStyle(.secondary)
                LoginItemRow(context: context)
            } header: {
                PaneHeader(title: "General", text: nil)
            }
            Section("Updates") {
                Toggle("Check for new versions once a day", isOn: Binding(
                    get: { model.settings.checkForUpdates },
                    set: { value in context.attempt { try model.updateSettings("Change the update check") { $0.checkForUpdates = value } } }))
                Text("This is the only thing Lifeboat ever asks the internet. The request carries nothing about you or your data, and nothing is installed without you.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                UpdateStatusRow(context: context)
            }
            Section("Help") {
                HStack {
                    Text("Getting-started guide")
                    Spacer()
                    Button("Start Over") { model.resetGuide() }
                        .disabled(!model.isEnabled(.guide))
                    Button("Show in the Sidebar") { context.attempt { try model.showGuide() } }
                        .disabled(!model.isEnabled(.guide))
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Diagnostics log")
                        Text("Kept on this Mac only. It never holds addresses or page titles.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("View Log…") { model.showAuxiliaryPanel(.diagnosticsLog) }
                        .disabled(!model.isEnabled(.diagnostics))
                    Button("Reveal Diagnostics Log") { context.attempt { try model.revealDiagnosticsLog() } }
                        .disabled(!model.isEnabled(.diagnostics))
                }
            }
        }
    }
}

private struct LoginItemRow: View {
    let context: SettingsContext

    var body: some View {
        let _ = context.loginItemRevision
        let status = context.system.loginItem.status
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Open Lifeboat when you log in", isOn: Binding(get: { context.startsAtLogin },
                                                                  set: { context.setStartsAtLogin($0) }))
            switch status {
            case .needsApproval:
                HStack {
                    NoteLine(text: "macOS needs you to allow this under Login Items in System Settings.", tone: .warning)
                    Button("Open Login Items") { context.system.openWebPage(SettingsContext.loginItemsSettingsURL) }
                }
            case .unavailable(let reason):
                NoteLine(text: reason, tone: .warning)
            case .enabled, .disabled:
                EmptyView()
            }
        }
    }
}

private struct UpdateStatusRow: View {
    let context: SettingsContext

    var body: some View {
        if let updates = context.system.updates {
            HStack {
                switch updates.state {
                case .available(let release):
                    NoteLine(text: "\(release.title) is available. You have \(context.system.appVersion).", tone: .success)
                    Spacer()
                    Button("Download…") { context.system.openWebPage(release.pageURL) }
                case .notSetUp:
                    NoteLine(text: "This copy of Lifeboat has no address to check for updates.")
                    Spacer()
                case .checking:
                    ProgressView().controlSize(.small)
                    Text("Checking…").foregroundStyle(.secondary)
                    Spacer()
                case .upToDate, .idle:
                    Text(lastChecked(updates)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { Task { await updates.checkNow() } }
                        .disabled(!context.model.settings.checkForUpdates)
                }
            }
        } else {
            Text("This copy of Lifeboat does not check for updates.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func lastChecked(_ updates: UpdateChecker) -> String {
        if updates.state == .upToDate { return "Lifeboat \(context.system.appVersion) is the newest version." }
        guard let date = updates.lastSuccess else { return "Not checked yet." }
        return "Last checked \(date.formatted(date: .abbreviated, time: .shortened))."
    }
}

// MARK: - Browsers

struct BrowsersPane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }

    var body: some View {
        Form {
            Section {
                ForEach(installedRows) { row in BrowserSettingsRow(context: context, row: row) }
            } header: {
                PaneHeader(title: "Browsers", text: "Lifeboat drives the browsers you connect. Disconnecting one keeps everything Lifeboat saved for it; connecting it again brings it all back.")
            }
            let missing = missingRows
            if !missing.isEmpty {
                Section("Not installed") {
                    ForEach(missing) { row in
                        HStack {
                            Text(row.browser.displayName)
                            Spacer()
                            if let url = row.browser.downloadURL {
                                Button("Get \(row.browser.displayName)") { context.system.openWebPage(url) }
                            }
                        }
                    }
                }
            }
            Section {
                HStack {
                    Text("Private and Incognito windows are never listed or stored.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Again") { Task { await model.refreshBrowsers() } }
                }
            }
        }
    }

    private var installedRows: [SetupBrowserRow] { model.setup.browsers.filter(\.isInstalled) }
    private var missingRows: [SetupBrowserRow] {
        model.setup.browsers.filter { !$0.isInstalled && SetupFlow.alwaysListed.contains($0.id) }
    }
}

private struct BrowserSettingsRow: View {
    let context: SettingsContext
    let row: SetupBrowserRow
    @State private var showsExplanation = false

    var body: some View {
        let model = context.model
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: LBSpacing.l) {
                BrowserIcon(bundleIdentifier: row.browser.bundleIdentifier, side: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.browser.displayName).font(.system(size: 13, weight: .medium))
                    Text(statusLine).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Connect \(row.browser.displayName)", isOn: Binding(get: { row.isChosen }, set: { on in
                    if on {
                        // The sentence first; macOS asks only when the user goes on.
                        if row.status == .notConnected, row.isRunning { showsExplanation = true } else {
                            Task { await context.attempt { try await model.connectBrowser(row.id) } }
                        }
                    } else {
                        context.attempt { try model.disconnectBrowser(row.id) }
                    }
                }))
                .toggleStyle(.switch)
                .labelsHidden()
            }
            if showsExplanation {
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.permissionExplanation).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Not Now") { showsExplanation = false }
                        Button("Continue") {
                            showsExplanation = false
                            Task { await context.attempt { try await model.connectBrowser(row.id) } }
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(LBSpacing.m)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            }
            if let problem = row.problem, row.isChosen {
                HStack(alignment: .firstTextBaseline) {
                    NoteLine(text: problem.message, tone: problem.status == .accessDenied ? .problem : .warning)
                    Spacer()
                    if let fix = problem.fix, fix.kind != .connectBrowser {
                        Button(fix.title) { Task { await context.attempt { try await model.performFix(for: problem) } } }
                    }
                }
            }
            if !row.profiles.isEmpty {
                Text("Profiles: " + row.profiles.map(\.name).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(BrowserLimits.lines(for: row.browser, isPaired: model.isPaired(row.id)), id: \.self) { line in
                Text("• " + line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var statusLine: String {
        var text = row.statusText
        if row.status == .connected { text += " · \(row.openTabCount) open tabs" }
        return text
    }
}

/// What a browser cannot do through Lifeboat, said in plain sight (constitution principle 5).
public enum BrowserLimits {
    public static func lines(for browser: BrowserDescriptor, isPaired: Bool) -> [String] {
        var lines: [String] = []
        let capabilities = browser.capabilities
        if browser.family == .safari {
            lines.append("Profiles cannot be chosen: a link opens in the Safari profile used last.")
        } else if !capabilities.profiles {
            lines.append("Lifeboat cannot open links in a chosen profile of \(browser.displayName).")
        }
        if !capabilities.chromelessMiniWindow {
            lines.append("The mini window is a small ordinary window and keeps its toolbar.")
        }
        if isPaired {
            lines.append("Paired with the Lifeboat extension: changes arrive at once.")
        } else {
            lines.append("Lifeboat looks for changes every second while \(browser.displayName) is in front and every 5 seconds otherwise.")
            if browser.id == .opera {
                lines.append("Opera cannot pair with the Lifeboat extension, so Peek, Split View, Boosts and media controls are not available.")
            } else {
                lines.append("Peek, Split View, Boosts and media controls need the Lifeboat extension\(browser.family == .safari ? " (in Safari's settings, Extensions)" : "").")
            }
        }
        if browser.family == .safari {
            lines.append("Safari cannot move a tab between windows: moving a tab to another Space reopens its page there.")
            lines.append("Split View is not available in Safari.")
        }
        return lines
    }
}

// MARK: - Spaces

struct SpacesPane: View {
    @Bindable var context: SettingsContext
    private var model: LifeboatModel { context.model }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                PaneHeader(title: "Spaces", text: "Drag to reorder.", standalone: true)
                List(selection: $context.selectedSpace) {
                    ForEach(Array(model.spaces.enumerated()), id: \.element.id) { index, space in
                        HStack(spacing: LBSpacing.m) {
                            SpaceMark(icon: space.icon, colorHex: space.color, name: space.name, side: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(space.name)
                                Text(BrowserCatalogNames.name(of: space.homeBrowser)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if index < 9 { Text("⌃\(index + 1)").font(.caption).foregroundStyle(.tertiary) }
                        }
                        .tag(space.id)
                        .accessibilityLabel("\(space.name), Space \(index + 1)")
                    }
                    .onMove { from, to in
                        guard let first = from.first, model.spaces.indices.contains(first) else { return }
                        let id = model.spaces[first].id
                        context.attempt { try model.moveSpace(id, toIndex: to > first ? to - 1 : to) }
                    }
                }
                .listStyle(.inset)
                HStack {
                    Button {
                        context.attempt {
                            let space = try model.createSpace(name: "New Space", color: nil, icon: nil,
                                                              homeBrowser: model.connections.first { $0.isConnected }?.id ?? .safari,
                                                              profile: nil, archivePeriod: .hours12)
                            context.selectedSpace = space.id
                        }
                    } label: { Label("New Space", systemImage: "plus") }
                    Spacer()
                }
                // In line with the heading, and level with the editor's buttons beside it.
                .padding(.horizontal, PaneHeader.margin)
                .padding(.top, LBSpacing.m)
                .padding(.bottom, LBSpacing.xxl)
            }
            .frame(width: 210)
            Divider()
            Group {
                if let id = context.selectedSpace ?? model.spaces.first?.id {
                    SpaceEditorView(model: model, spaceID: id) { context.selectedSpace = nil }
                        .id(id)
                } else {
                    Text("No Spaces yet.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            // The editor's own background runs up under the title bar; its padding keeps its
            // first row level with the list's heading.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

// MARK: - Sidebar

struct SidebarPane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }

    var body: some View {
        Form {
            Section {
                Picker("Position", selection: Binding(get: { model.settings.sidebarMode },
                                                      set: { mode in context.attempt { try model.setSidebarMode(mode) } })) {
                    Text("Floating").tag(SidebarMode.floating)
                    Text("Docked to the left of the browser").tag(SidebarMode.dockedLeft)
                    Text("Docked to the right of the browser").tag(SidebarMode.dockedRight)
                }
                .pickerStyle(.radioGroup)
                DockingAccessRow(context: context)
                Toggle("Make room for the sidebar (moves and resizes the browser window)", isOn: Binding(
                    get: { model.settings.sidebarAttach },
                    set: { on in context.attempt { try model.updateSettings { $0.sidebarAttach = on } } }))
                    .disabled(model.settings.sidebarMode == .floating)
                Text(SidebarPanelController.attachExplanation)
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } header: {
                PaneHeader(title: "Sidebar", text: nil)
            }
            Section("Look") {
                Picker("Text size", selection: Binding(get: { model.settings.sidebarTextSize },
                                                       set: { size in context.attempt { try model.setSidebarTextSize(size) } })) {
                    ForEach(SidebarTextSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Icons only (compact)", isOn: Binding(get: { model.settings.compactSidebar },
                                                             set: { on in context.attempt { try model.setCompactSidebar(on) } }))
                Toggle("Preview a closed folder when the pointer rests on it", isOn: Binding(
                    get: { model.settings.folderHoverPreview },
                    set: { on in context.attempt { try model.setFolderHoverPreview(on) } }))
                Toggle("Swiping past the last Space goes round to the first", isOn: Binding(
                    get: { model.settings.spaceWrapAround },
                    set: { on in context.attempt { try model.setSpaceWrapAround(on) } }))
            }
            Section("Showing the sidebar") {
                Toggle("Show it when the pointer rests on the screen edge", isOn: Binding(
                    get: { model.settings.sidebarEdgeReveal },
                    set: { on in context.attempt { try model.setSidebarEdgeReveal(on) } }))
                if model.settings.sidebarEdgeReveal {
                    AccessibilityAskRow(context: context, sentence: SidebarComfort.edgeRevealExplanation)
                }
            }
        }
    }
}

/// The sentence before macOS is asked for Accessibility, for docking.
private struct DockingAccessRow: View {
    let context: SettingsContext

    var body: some View {
        switch context.sidebar.dockingStatus.docking {
        case .needsAccess(let asked):
            VStack(alignment: .leading, spacing: 6) {
                Text(asked ? SidebarPanelController.accessWaiting : SidebarPanelController.accessExplanation)
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if !asked {
                        Button("Not Now") { context.sidebar.declineAccess() }
                        Button("Continue") { context.sidebar.continueWithAccess() }
                    } else {
                        Button("Open Accessibility Settings") {
                            context.system.openWebPage(SidebarPane.accessibilitySettingsURL)
                        }
                    }
                }
            }
        case .waitingForWindow:
            NoteLine(text: "The sidebar is hidden until the browser has a window to sit beside.")
        case .floating, .docked:
            EmptyView()
        }
    }
}

extension SidebarPane {
    static let accessibilitySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
}

/// One sentence, then the button that makes macOS ask for Accessibility.
struct AccessibilityAskRow: View {
    let context: SettingsContext
    let sentence: String
    @State private var asked = false

    var body: some View {
        if !context.system.accessibility.isTrusted {
            VStack(alignment: .leading, spacing: 6) {
                Text(sentence).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                if asked {
                    HStack {
                        NoteLine(text: "Switch Lifeboat on under Accessibility in System Settings.")
                        Button("Open Accessibility Settings") { context.system.openWebPage(SidebarPane.accessibilitySettingsURL) }
                    }
                } else {
                    Button("Allow Access…") {
                        asked = true
                        context.system.accessibility.requestTrust()
                    }
                }
            }
        }
    }
}

// MARK: - Mini window

struct MiniWindowPane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }

    static let idleChoices: [Double] = [1, 3, 6, 12, 24, 72]

    var body: some View {
        let info = model.miniWindowSettings
        Form {
            Section {
                Toggle("Open links from other apps in a mini window", isOn: Binding(
                    get: { info.isEnabled }, set: { on in context.attempt { try model.setMiniWindowEnabled(on) } }))
                Text(info.isEnabled
                     ? "A link you click in Mail, Slack or any other app opens in a small window you can glance at, unless a routing rule sends it elsewhere."
                     : "Links from other apps open as a tab in the active Space.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } header: {
                PaneHeader(title: "Mini Window", text: nil)
            }
            Section("Browser") {
                Picker("Mini windows open in", selection: Binding(get: { info.browser?.rawValue ?? "" }, set: { id in
                    context.attempt { try model.setMiniWindowBrowser(id.isEmpty ? nil : BrowserID(id)) }
                })) {
                    ForEach(info.choices) { choice in Text(choice.name).tag(choice.browser.rawValue as String) }
                }
                .disabled(info.choices.isEmpty)
                if !info.explanation.isEmpty {
                    NoteLine(text: info.explanation)
                }
                if let choice = info.choices.first(where: { $0.browser == info.browser }), !choice.note.isEmpty, choice.note != info.explanation {
                    NoteLine(text: choice.note)
                }
            }
            Section("Closing by itself") {
                Picker("Archive and close a mini window left alone for", selection: Binding(
                    get: { info.idleHours }, set: { hours in context.attempt { try model.setMiniWindowIdleHours(hours) } })) {
                    ForEach(Self.idleChoices + (Self.idleChoices.contains(info.idleHours) ? [] : [info.idleHours]), id: \.self) { hours in
                        Text(hours == 1 ? "1 hour" : "\(Int(hours)) hours").tag(hours)
                    }
                }
                Text("Its page goes to the archive first, so it can be found again.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Links from other apps") {
                DefaultBrowserRow(context: context)
                if let shortcut = model.shortcuts.binding(for: CommandCatalog.ID.miniWindowNew)?.shortcut {
                    HStack {
                        Text("An empty mini window with a search field")
                        Spacer()
                        KeyCaps(display: shortcut.displayString, spoken: shortcut.spokenString)
                    }
                }
            }
        }
        .task { await model.refreshDefaultBrowser() }
    }
}

private struct DefaultBrowserRow: View {
    let context: SettingsContext

    var body: some View {
        let state = context.model.defaultBrowser
        VStack(alignment: .leading, spacing: 6) {
            switch state.status {
            case .isDefault:
                NoteLine(text: "Lifeboat is your default browser, so it catches links from other apps.", tone: .success)
            case .notDefault, .unknown:
                if let explanation = state.explanation {
                    Text(explanation).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
                if state.offersMakeDefault {
                    HStack {
                        Text("macOS asks you to confirm.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Make Lifeboat the Default Browser") {
                            Task { await context.attempt { try await context.model.makeDefaultBrowser() } }
                        }
                    }
                }
            }
        }
    }
}
