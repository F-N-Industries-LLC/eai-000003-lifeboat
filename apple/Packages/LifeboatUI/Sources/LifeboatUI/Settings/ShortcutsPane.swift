import AppKit
import Carbon.HIToolbox
import LifeboatCore
import SwiftUI

/// Recording, conflicts and resetting for the shortcuts pane. Every command in the registry is
/// listed; a shortcut another command uses is not taken silently: the user is asked to replace it.
@MainActor
@Observable
public final class ShortcutsPaneState {
    /// The command whose recorder is listening. Every way recording starts or ends goes through
    /// here, so Lifeboat's hot keys are let go for exactly as long as a recorder listens.
    public private(set) var recording: String? {
        didSet { if (recording != nil) != (oldValue != nil) { onRecordingChanged?(recording != nil) } }
    }
    /// Told when a recorder starts or stops listening. Settings use it to suspend the hot keys.
    @ObservationIgnored var onRecordingChanged: (@MainActor (Bool) -> Void)?
    /// A shortcut that another command uses, waiting for "Replace".
    public private(set) var conflict: Conflict?
    public private(set) var problem: String?
    public var filter = ""

    public struct Conflict: Equatable, Sendable {
        public var commandID: String
        public var shortcut: Shortcut
        public var others: [String]
    }

    private let model: LifeboatModel

    init(model: LifeboatModel) {
        self.model = model
    }

    /// The rows to show, by category, in the registry's order.
    public var groups: [(category: String, rows: [CommandRow])] {
        let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
        var order: [String] = []
        var byCategory: [String: [CommandRow]] = [:]
        for row in model.commandRows {
            if !needle.isEmpty, !row.title.lowercased().contains(needle), !row.category.lowercased().contains(needle) { continue }
            if byCategory[row.category] == nil { order.append(row.category) }
            byCategory[row.category, default: []].append(row)
        }
        return order.map { ($0, byCategory[$0] ?? []) }
    }

    public func startRecording(_ commandID: String) {
        recording = commandID
        conflict = nil
        problem = nil
    }

    public func stopRecording() { recording = nil }

    /// A key combination was pressed while recording. A clash with another command is held as a
    /// conflict until the user replaces it or cancels.
    public func record(_ shortcut: Shortcut, for commandID: String) {
        recording = nil
        problem = nil
        let others = model.commandsUsing(shortcut, except: commandID)
        if !others.isEmpty {
            conflict = Conflict(commandID: commandID, shortcut: shortcut, others: others.map(\.title))
            return
        }
        apply(shortcut, for: commandID, replacing: false)
    }

    public func replaceConflict() {
        guard let conflict else { return }
        self.conflict = nil
        apply(conflict.shortcut, for: conflict.commandID, replacing: true)
    }

    public func cancelConflict() { conflict = nil }

    public func clear(_ commandID: String) {
        recording = nil
        apply(nil, for: commandID, replacing: false)
    }

    public func reset(_ commandID: String) {
        do { try model.resetShortcut(for: commandID); problem = nil } catch { problem = LifeboatModel.describe(error) }
    }

    public func resetAll() {
        conflict = nil
        do { try model.resetAllShortcuts(); problem = nil } catch { problem = LifeboatModel.describe(error) }
    }

    private func apply(_ shortcut: Shortcut?, for commandID: String, replacing: Bool) {
        do {
            try model.setShortcut(shortcut, for: commandID, replacingConflicts: replacing)
        } catch {
            problem = LifeboatModel.describe(error)
        }
    }

    /// Whether the row's shortcut differs from the registry's default.
    public func isCustomised(_ commandID: String) -> Bool {
        model.shortcuts.binding(for: commandID).map { !$0.isDefault } ?? false
    }

    /// Reads a key press into a shortcut. Nil for a press that cannot be a shortcut (a plain letter
    /// with no modifier, or a key with no fixed position).
    public static func shortcut(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Shortcut? {
        var modifiers: Shortcut.Modifiers = []
        if modifierFlags.contains(.control) { modifiers.insert(.control) }
        if modifierFlags.contains(.option) { modifiers.insert(.option) }
        if modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if modifierFlags.contains(.command) { modifiers.insert(.command) }
        guard let key = HotKeyCode.keyCodes.first(where: { $0.value == Int(keyCode) && $0.key != "+" })?.key else { return nil }
        let isFunctionKey = key.hasPrefix("F") && key.count > 1 && Int(key.dropFirst()) != nil
        // Without Command, Control or Option a key would stop typing that letter everywhere.
        guard isFunctionKey || !modifiers.subtracting(.shift).isEmpty else { return nil }
        return Shortcut(modifiers: modifiers, key: key)
    }
}

/// Every command's shortcut, with a recorder, conflict detection and reset (constitution principle 10).
struct ShortcutsPane: View {
    let context: SettingsContext
    private var state: ShortcutsPaneState { context.shortcuts }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: "Shortcuts",
                       text: "Click a shortcut, then press the keys you want. Delete clears it, Escape keeps it as it was.",
                       standalone: true)
            NewTabOptionRow(context: context)
                .padding(.horizontal, 20).padding(.top, LBSpacing.l)
            CommandBarOptionsRow(context: context)
                .padding(.horizontal, 20).padding(.top, LBSpacing.xl)
            HStack {
                TextField("Find a command", text: Binding(get: { state.filter }, set: { state.filter = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Spacer()
                Button("Reset All") { state.resetAll() }
            }
            .padding(.horizontal, 20).padding(.top, LBSpacing.xl).padding(.bottom, LBSpacing.m)
            if let conflict = state.conflict {
                HStack {
                    NoteLine(text: "\(conflict.shortcut.displayString) is used by “\(conflict.others.joined(separator: "”, “"))”. Use it here instead?", tone: .warning)
                    Spacer()
                    Button("Cancel") { state.cancelConflict() }
                    Button("Replace") { state.replaceConflict() }.keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20).padding(.bottom, 6)
            }
            if let problem = state.problem {
                NoteLine(text: problem, tone: .problem).padding(.horizontal, 20).padding(.bottom, 6)
            }
            List {
                ForEach(state.groups, id: \.category) { group in
                    Section(MenuController.menuTitle(for: group.category)) {
                        ForEach(group.rows) { row in
                            ShortcutRow(context: context, row: row)
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
        // Leaving the pane mid-recording stops the recorder, so the hot keys come back.
        .onDisappear { state.stopRecording() }
    }
}

/// "⌘T opens the command bar": the option, the sentence before macOS is asked for
/// Accessibility, and where the takeover stands.
private struct NewTabOptionRow: View {
    let context: SettingsContext

    var body: some View {
        let model = context.model
        let takeover = context.newTab
        VStack(alignment: .leading, spacing: 6) {
            Toggle("⌘T in a connected browser opens the command bar", isOn: Binding(
                get: { model.settings.commandBarReplacesNewTab },
                set: { on in context.attempt { try model.setCommandBarReplacesNewTab(on) } }))
                .disabled(!model.isEnabled(.commandBar))
            switch takeover.state {
            case .off:
                Text("In every other app, and in browsers you have not connected, ⌘T is left alone.")
                    .font(.caption).foregroundStyle(.secondary)
            case .needsAccess:
                Text(NewTabTakeover.accessExplanation).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Not Now") { context.attempt { try model.setCommandBarReplacesNewTab(false) } }
                    Button("Continue") { takeover.requestAccess() }.keyboardShortcut(.defaultAction)
                }
            case .waitingForAccess:
                HStack {
                    NoteLine(text: NewTabTakeover.waitingExplanation)
                    Button("Open Accessibility Settings") { context.system.openWebPage(SidebarPane.accessibilitySettingsURL) }
                }
            case .active:
                NoteLine(text: "On. If Lifeboat ever cannot answer at once, ⌘T goes to the browser as usual.", tone: .success)
            case .failed(let message):
                NoteLine(text: message, tone: .warning)
            }
        }
    }
}

/// What the command bar searches besides Lifeboat's own lists (X6, X9 item 2).
private struct CommandBarOptionsRow: View {
    let context: SettingsContext

    var body: some View {
        let model = context.model
        let sources = model.externalSources
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Forgive small typing mistakes in the command bar", isOn: Binding(
                get: { model.settings.commandBarTypos },
                set: { on in context.attempt { try model.updateSettings("Change typing-mistake matching") { $0.commandBarTypos = on } } }))
            HStack(spacing: 18) {
                Toggle("Search the browser's bookmarks", isOn: Binding(
                    get: { model.settings.bookmarksInCommandBar },
                    set: { on in context.attempt { try model.setBookmarksInCommandBar(on) } }))
                Toggle("Search its history", isOn: Binding(
                    get: { model.settings.historyInCommandBar },
                    set: { on in context.attempt { try model.setHistoryInCommandBar(on) } }))
            }
            .disabled(!sources.isAvailable && !model.settings.bookmarksInCommandBar && !model.settings.historyInCommandBar)
            Text(sources.note ?? (sources.isAvailable
                ? "Asked as you type, through the paired extension. Nothing is copied into Lifeboat."
                : "Needs the Lifeboat extension, paired with this app, in the browser to search."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!model.isEnabled(.commandBar))
    }
}

private struct ShortcutRow: View {
    let context: SettingsContext
    let row: CommandRow

    var body: some View {
        let state = context.shortcuts
        let refused = context.hotKeys.refused[row.id]
        HStack(spacing: LBSpacing.m) {
            VStack(alignment: .leading, spacing: 1) {
                let isOff = row.module.map { !context.model.isEnabled($0) } ?? false
                Text(row.title).foregroundStyle(isOff ? .secondary : .primary)
                if isOff, let module = row.module {
                    Text("\(module.title) is switched off under Features").font(.caption).foregroundStyle(.secondary)
                } else if refused != nil {
                    Text("Another app holds this shortcut, so it does nothing in Lifeboat.").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            ShortcutRecorder(shortcut: row.shortcut, isRecording: state.recording == row.id,
                             start: { state.startRecording(row.id) },
                             record: { state.record($0, for: row.id) },
                             clear: { state.clear(row.id) },
                             cancel: { state.stopRecording() })
                .frame(width: 150, height: 24)
                .accessibilityLabel("Shortcut for \(row.title)")
                .accessibilityValue(row.shortcut?.spokenString ?? "none")
            Button {
                state.reset(row.id)
            } label: { Image(systemName: "arrow.uturn.backward") }
            .buttonStyle(.borderless)
            .help("Reset to the default")
            .accessibilityLabel("Reset the shortcut for \(row.title)")
            .opacity(state.isCustomised(row.id) ? 1 : 0)
            .disabled(!state.isCustomised(row.id))
        }
    }
}

/// A field that shows a shortcut and, once clicked, records the next key combination.
struct ShortcutRecorder: NSViewRepresentable {
    let shortcut: Shortcut?
    let isRecording: Bool
    let start: () -> Void
    let record: (Shortcut) -> Void
    let clear: () -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        configure(view)
        return view
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        configure(view)
    }

    private func configure(_ view: RecorderView) {
        view.shortcut = shortcut
        view.isRecording = isRecording
        view.onStart = start
        view.onRecord = record
        view.onClear = clear
        view.onCancel = cancel
        if isRecording, view.window?.firstResponder !== view { view.window?.makeFirstResponder(view) }
        view.needsDisplay = true
    }

    final class RecorderView: NSView {
        var shortcut: Shortcut?
        var isRecording = false
        var onStart: () -> Void = {}
        var onRecord: (Shortcut) -> Void = { _ in }
        var onClear: () -> Void = {}
        var onCancel: () -> Void = {}

        override var acceptsFirstResponder: Bool { true }
        override var focusRingType: NSFocusRingType { get { .exterior } set {} }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            onStart()
        }

        override func resignFirstResponder() -> Bool {
            if isRecording { onCancel() }
            return true
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard isRecording, window?.firstResponder === self else { return false }
            keyDown(with: event)
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard isRecording else {
                if event.keyCode == UInt16(kVK_Space) || event.keyCode == UInt16(kVK_Return) { onStart() } else { super.keyDown(with: event) }
                return
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.isDisjoint(with: [.command, .control, .option, .shift]) {
                switch Int(event.keyCode) {
                case kVK_Escape: onCancel(); return
                case kVK_Delete, kVK_ForwardDelete: onClear(); return
                default: break
                }
            }
            if let shortcut = ShortcutsPaneState.shortcut(keyCode: event.keyCode, modifierFlags: flags) {
                onRecord(shortcut)
            } else {
                NSSound.beep()
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let rect = bounds.insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
            path.fill()
            (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            path.lineWidth = 1
            path.stroke()
            let text: String
            let color: NSColor
            if isRecording {
                text = "Press the keys…"
                color = .secondaryLabelColor
            } else if let shortcut {
                text = shortcut.displayString
                color = .labelColor
            } else {
                text = "None"
                color = .tertiaryLabelColor
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: color]
            let size = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
        }
    }
}
