import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The rule being added or edited, with what is wrong with it as it is typed.
@MainActor
@Observable
public final class RuleEditorState {
    /// Nil while no rule is being edited. `editing` is the rule being changed, nil for a new one.
    public private(set) var draft: RuleDraft?
    public private(set) var editing: RuleID?
    public private(set) var saveProblem: String?
    /// The test field.
    public var testAddress = ""
    public var testSource = ""

    private let model: LifeboatModel

    init(model: LifeboatModel) {
        self.model = model
    }

    public var isOpen: Bool { draft != nil }

    public func begin(_ rule: RoutingRule? = nil) {
        editing = rule?.id
        draft = rule.map(RuleDraft.init) ?? RuleDraft(matchType: .hostIs, destination: model.ruleDestinationOptions.first?.destination)
        saveProblem = nil
    }

    public func update(_ change: (inout RuleDraft) -> Void) {
        guard var draft else { return }
        change(&draft)
        self.draft = draft
        saveProblem = nil
    }

    /// What is wrong with the rule as it stands, one sentence each.
    public var problems: [String] {
        guard let draft else { return [] }
        return model.problems(in: draft).map(\.message)
    }

    /// Saves the rule. Returns false and says why when it cannot be saved.
    @discardableResult
    public func save() -> Bool {
        guard let draft else { return false }
        do {
            if let editing { try model.updateRule(editing, draft) } else { _ = try model.addRule(draft) }
            self.draft = nil
            editing = nil
            saveProblem = nil
            return true
        } catch {
            saveProblem = LifeboatModel.describe(error)
            return false
        }
    }

    public func cancel() {
        draft = nil
        editing = nil
        saveProblem = nil
    }

    /// Which rule a pasted address would trigger (F6 requirement 6). Opens nothing.
    public var testResult: RouteTestResult? {
        let address = testAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        let source = testSource.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.testRoute(address, from: source.isEmpty ? nil : SourceApp(identifier: source, displayName: source))
    }

    static func title(of type: RuleMatchType) -> String {
        switch type {
        case .contains: return "Address contains"
        case .startsWith: return "Address starts with"
        case .hostIs: return "Host is"
        case .hostEndsWith: return "Host ends with"
        case .regex: return "Address matches the regular expression"
        }
    }

    static func placeholder(for type: RuleMatchType) -> String {
        switch type {
        case .contains: return "github.com/acme"
        case .startsWith: return "https://docs.example.com/"
        case .hostIs: return "zoom.us"
        case .hostEndsWith: return "example.com"
        case .regex: return #"^https://(www\.)?figma\.com/"#
        }
    }
}

/// Link routing (F6): ordered rules with drag to reorder, a switch for each, every match type and
/// destination (never a Safari profile), the fallback, and the test field.
struct RoutingPane: View {
    let context: SettingsContext
    private var model: LifeboatModel { context.model }
    private var editor: RuleEditorState { context.rules }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: "Link Routing",
                       text: "Links from other apps, and pages restored from the archive, go where the first matching rule says. Drag to change the order.",
                       standalone: true)
            if !model.isEnabled(.routing) {
                NoteLine(text: "Link routing is switched off under Features, so every link takes the fallback. The rules are kept.", tone: .warning)
                    .padding(.horizontal, 20).padding(.top, 8)
            }
            List {
                ForEach(model.rules) { row in
                    RuleRowView(context: context, row: row)
                }
                .onMove { from, to in
                    guard let first = from.first, model.rules.indices.contains(first) else { return }
                    let id = model.rules[first].id
                    context.attempt { try model.moveRule(id, toIndex: to > first ? to - 1 : to) }
                }
                if model.rules.isEmpty {
                    Text("No rules yet. Every link takes the fallback below.").foregroundStyle(.secondary)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .frame(minHeight: 150)
            .disabled(!model.isEnabled(.routing))
            HStack {
                Button { editor.begin() } label: { Label("Add Rule", systemImage: "plus") }
                    .disabled(!model.isEnabled(.routing))
                Spacer()
                Picker("Everything else opens in", selection: Binding(get: { model.routingFallback }, set: { kind in
                    context.attempt { try model.setRoutingFallback(kind) }
                })) {
                    Text("A mini window").tag(RoutingFallbackKind.miniWindow)
                    Text("The active Space").tag(RoutingFallbackKind.activeSpace)
                }
                .fixedSize()
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            Divider()
            RuleTestField(editor: editor)
                .padding(.horizontal, PaneHeader.margin).padding(.top, LBSpacing.l).padding(.bottom, PaneHeader.margin)
        }
        .sheet(isPresented: Binding(get: { editor.isOpen }, set: { if !$0 { editor.cancel() } })) {
            RuleEditorSheet(context: context)
        }
    }
}

private struct RuleRowView: View {
    let context: SettingsContext
    let row: RuleRow

    var body: some View {
        HStack(spacing: LBSpacing.m) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            Toggle("Use this rule", isOn: Binding(get: { row.rule.enabled }, set: { on in
                context.attempt { try context.model.setRuleEnabled(row.id, on) }
            }))
            .labelsHidden()
            .toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.summary).font(.system(size: 13)).foregroundStyle(row.rule.enabled ? .primary : .secondary)
                if let source = row.rule.sourceApp, !source.isEmpty {
                    Text("Only links from \(source)").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(row.problems, id: \.self) { problem in
                    NoteLine(text: problem.message, tone: .problem)
                }
            }
            Spacer()
            Button("Edit") { context.rules.begin(row.rule) }.buttonStyle(.link)
            Button {
                context.attempt { try context.model.deleteRule(row.id) }
            } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless)
            .accessibilityLabel("Delete the rule \(row.summary)")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.summary + (row.rule.enabled ? "" : ", switched off"))
    }
}

private struct RuleTestField: View {
    @Bindable var editor: RuleEditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Test an address").font(.system(size: 12, weight: .semibold))
            HStack {
                TextField("Paste an address", text: $editor.testAddress)
                    .textFieldStyle(.roundedBorder)
                TextField("From the app (optional)", text: $editor.testSource)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
            }
            if let result = editor.testResult {
                NoteLine(text: result.summary, tone: result.rule == nil ? .info : .success)
            } else {
                Text("Shows which rule an address would trigger. Nothing is opened.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct RuleEditorSheet: View {
    let context: SettingsContext
    private var editor: RuleEditorState { context.rules }

    var body: some View {
        let draft = editor.draft ?? RuleDraft()
        ThemedRoot(spaceHex: nil, isTinted: false) {
            VStack(alignment: .leading, spacing: LBSpacing.l) {
                Text(editor.editing == nil ? "New Rule" : "Edit Rule").font(.system(size: 15, weight: .semibold))
                Form {
                    Picker("When", selection: Binding(get: { draft.matchType }, set: { type in editor.update { $0.matchType = type } })) {
                        ForEach(RuleMatchType.allCases, id: \.self) { Text(RuleEditorState.title(of: $0)).tag($0) }
                    }
                    TextField("Value", text: Binding(get: { draft.matchValue }, set: { value in editor.update { $0.matchValue = value } }),
                              prompt: Text(RuleEditorState.placeholder(for: draft.matchType)))
                    TextField("Only from the app", text: Binding(get: { draft.sourceApp ?? "" }, set: { value in
                        editor.update { $0.sourceApp = value.isEmpty ? nil : value }
                    }), prompt: Text("Any app (or a name such as Slack)"))
                    Picker("Open in", selection: Binding(get: { draft.destination }, set: { destination in
                        editor.update { $0.destination = destination }
                    })) {
                        ForEach(context.model.ruleDestinationOptions) { option in
                            Text(option.title).tag(Optional(option.destination))
                        }
                    }
                }
                .formStyle(.columns)
                Text("Safari profiles cannot be chosen: Safari offers no way to open a link in a given profile.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(editor.problems, id: \.self) { NoteLine(text: $0, tone: .warning) }
                if let problem = editor.saveProblem { NoteLine(text: problem, tone: .problem) }
                HStack {
                    Spacer()
                    Button("Cancel") { editor.cancel() }.keyboardShortcut(.cancelAction)
                    Button("Save") { editor.save() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 520)
        }
    }
}
