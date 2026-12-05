import BrowserDriverKit
import Foundation

// The first-run guide (build document X9 item 7): a short checklist in the sidebar that ticks
// itself off as the user does each thing, and can be dismissed or brought back from settings.

/// One thing the guide asks a new user to try.
public enum GuideStep: String, CaseIterable, Sendable, Identifiable {
    case makeSpace
    case pinTab
    case openCommandBar
    case importFromArc

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .makeSpace: return "Make a Space"
        case .pinTab: return "Pin a tab"
        case .openCommandBar: return "Open the command bar"
        case .importFromArc: return "Import from Arc"
        }
    }

    public var detail: String {
        switch self {
        case .makeSpace: return "A Space keeps the tabs for one part of your day together."
        case .pinTab: return "Drag an open tab above the divider, and it stays."
        case .openCommandBar: return "One shortcut finds any tab, pin or archived page, and runs any action."
        case .importFromArc: return "Bring your Spaces, folders and pinned tabs over from Arc."
        }
    }

    /// The command a click on the row runs.
    public var commandID: String {
        switch self {
        case .makeSpace: return CommandCatalog.ID.spaceNew
        case .pinTab: return CommandCatalog.ID.tabPin
        case .openCommandBar: return CommandCatalog.ID.commandBarOpen
        case .importFromArc: return CommandCatalog.ID.arcImportStart
        }
    }
}

/// One row of the checklist.
public struct GuideItem: Identifiable, Equatable, Sendable {
    public var step: GuideStep
    public var title: String
    public var detail: String
    public var isDone: Bool
    /// The shortcut of the row's command, for showing beside it.
    public var shortcut: Shortcut?
    public var accessibilityLabel: String

    public var id: String { step.rawValue }
}

/// The checklist as the sidebar shows it.
public struct GuideState: Equatable, Sendable {
    public var items: [GuideItem] = []
    /// False once the user has dismissed the guide, before setup is finished, and while the
    /// feature is switched off.
    public var isVisible = false
    public var isDismissed = false

    public init() {}

    public var completedCount: Int { items.filter(\.isDone).count }
    public var isComplete: Bool { !items.isEmpty && items.allSatisfy(\.isDone) }
    /// "2 of 4 done"
    public var progress: String { "\(completedCount) of \(items.count) done" }
}

public extension LifeboatModel {
    internal static let guideKey = "guide"

    /// The steps that are ticked, as stored on this Mac.
    internal var guideStepsDone: Set<GuideStep> {
        let stored = store.device.preferences[Self.guideKey]?["done"]?.arrayValue ?? []
        return Set(stored.compactMap { $0.stringValue.flatMap(GuideStep.init(rawValue:)) })
    }

    /// Ticks a step. A step stays ticked: deleting the Space later does not untick "Make a Space".
    func markGuideStep(_ step: GuideStep) {
        guard !guideStepsDone.contains(step) else { return }
        writeGuide { done, _ in done.insert(step) }
        refreshGuide()
    }

    /// The user closed the guide. It stays away until `showGuide()`.
    func dismissGuide() {
        writeGuide { _, dismissed in dismissed = true }
        refreshGuide()
    }

    /// Brings the guide back (the `help.guide` command, and the button in settings), with
    /// whatever is already ticked still ticked.
    func showGuide() throws {
        try require(.guide)
        writeGuide { _, dismissed in dismissed = false }
        if !isSidebarVisible { setSidebarVisible(true) }
        refreshGuide()
    }

    /// Unticks everything and shows the guide again, as on first run.
    func resetGuide() {
        writeGuide { done, dismissed in
            done = []
            dismissed = false
        }
        refreshGuide()
    }

    /// A click on a row of the checklist: runs that step's command.
    func performGuideStep(_ step: GuideStep) async throws {
        try await perform(step.commandID)
    }

    private func writeGuide(_ change: (inout Set<GuideStep>, inout Bool) -> Void) {
        var done = guideStepsDone
        var dismissed = store.device.preferences[Self.guideKey]?["dismissed"]?.boolValue ?? false
        change(&done, &dismissed)
        let stored = GuideStep.allCases.filter(done.contains).map { JSONValue.string($0.rawValue) }
        store.updateDevice { $0.preferences[Self.guideKey] = .object(["done": .array(stored), "dismissed": .bool(dismissed)]) }
    }

    /// Ticks what the user has done since the last look, and rebuilds the checklist. Called on every refresh.
    internal func refreshGuide() {
        let document = self.document
        var done = guideStepsDone
        var found: Set<GuideStep> = []
        // A Space the user made: any Space beyond the one setup created.
        let starter = store.device.preferences["starterSpaceId"]?.stringValue
        if document.spaces.contains(where: { $0.id != starter }) { found.insert(.makeSpace) }
        if document.items.contains(where: { $0.kind == .pin || $0.kind == .favorite || $0.kind == .splitPair }) { found.insert(.pinTab) }
        if commandBar.isOpen { found.insert(.openCommandBar) }
        if case .finished = arcImport { found.insert(.importFromArc) }
        if document.spaces.contains(where: { $0.extra["arcId"] != nil }) || document.items.contains(where: { $0.extra["arcId"] != nil }) {
            found.insert(.importFromArc)
        }
        // Nothing ticks itself before setup is finished: the Space setup makes is not the user's.
        let fresh = store.device.setupCompleted ? found.subtracting(done) : []
        if !fresh.isEmpty {
            writeGuide { stored, _ in stored.formUnion(fresh) }
            done.formUnion(fresh)
        }
        let dismissed = store.device.preferences[Self.guideKey]?["dismissed"]?.boolValue ?? false
        var state = GuideState()
        let table = shortcuts
        state.items = GuideStep.allCases.map { step in
            let isDone = done.contains(step)
            return GuideItem(step: step, title: step.title, detail: step.detail, isDone: isDone,
                             shortcut: table.binding(for: step.commandID)?.shortcut,
                             accessibilityLabel: "\(step.title), \(isDone ? "done" : "not done yet")")
        }
        state.isDismissed = dismissed
        state.isVisible = document.settings.isEnabled(.guide) && store.device.setupCompleted && !dismissed
        assign(\.guide, state)
    }
}
