import AppIntents
import Foundation
import LifeboatUI

// The Shortcuts actions of build document X4: "Open in Space" and "Switch Space". They are
// declared here, in the app target, where the system reads them when the app is built; what each
// does is in LifeboatUI (`LifeboatShortcutsActions`), which follows the rules of lifeboat:// links.

/// A Space, as Shortcuts lists and remembers it.
struct SpaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Space"
    static let defaultQuery = SpaceQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

/// The user's Spaces, in sidebar order.
struct SpaceQuery: EntityQuery {
    func entities(for identifiers: [SpaceEntity.ID]) async throws -> [SpaceEntity] {
        await all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [SpaceEntity] {
        await all()
    }

    private func all() async -> [SpaceEntity] {
        await LifeboatShortcutsActions.spaces().map { SpaceEntity(id: $0.id, name: $0.name) }
    }
}

/// Opens a web address as a tab in a Space, in that Space's browser.
struct OpenInSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Open in Space"
    static let description = IntentDescription("Opens a web address as a tab in one of your Lifeboat Spaces, in that Space's browser.")

    @Parameter(title: "Address")
    var address: URL

    @Parameter(title: "Space")
    var space: SpaceEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$address) in \(\.$space)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let said = try await LifeboatShortcutsActions.openInSpace(address: address.absoluteString, space: space.id)
        return .result(dialog: "\(said)")
    }
}

/// Switches to a Space: its browser window comes forward and the sidebar shows its tabs.
struct SwitchSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Space"
    static let description = IntentDescription("Switches Lifeboat to one of your Spaces and brings its browser window forward.")

    @Parameter(title: "Space")
    var space: SpaceEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Switch to \(\.$space)")
    }

    func perform() async throws -> some IntentResult {
        try await LifeboatShortcutsActions.switchSpace(named: space.id)
        return .result()
    }
}

/// The two actions, offered in Shortcuts and Spotlight without any setup.
struct LifeboatAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SwitchSpaceIntent(), phrases: ["Switch \(.applicationName) Space", "Switch Space in \(.applicationName)"],
                    shortTitle: "Switch Space", systemImageName: "square.stack.3d.up")
        AppShortcut(intent: OpenInSpaceIntent(), phrases: ["Open in a \(.applicationName) Space"],
                    shortTitle: "Open in Space", systemImageName: "arrow.up.right.square")
    }
}
