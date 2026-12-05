import BrowserDriverKit
import Foundation

/// What a command acts on, when its caller knows. Anything left nil is worked out by the command:
/// the tab the user is looking at, the active Space, the mini window in front.
public struct CommandContext: Equatable, Sendable {
    public var tab: TabRef?
    public var item: ItemID?
    public var space: SpaceID?
    public var window: WindowRef?
    /// Free text: a name for a new Space or folder, for example.
    public var text: String?
    /// The second tab of a command that takes two: the tab to split with.
    public var otherTab: TabRef?
    /// The browser of a command that names one: "open in another browser".
    public var browser: BrowserID?
    /// The Chromium profile directory in `browser`, when the command names one.
    public var profile: String?
    /// Several tabs at once, for a command a multi-selection was the target of.
    public var tabs: [TabRef]

    public init(tab: TabRef? = nil, item: ItemID? = nil, space: SpaceID? = nil, window: WindowRef? = nil,
                text: String? = nil, otherTab: TabRef? = nil, browser: BrowserID? = nil, profile: String? = nil,
                tabs: [TabRef] = []) {
        self.tab = tab
        self.item = item
        self.space = space
        self.window = window
        self.text = text
        self.otherTab = otherTab
        self.browser = browser
        self.profile = profile
        self.tabs = tabs
    }

    public static let none = CommandContext()
}

/// One command of the app: what it is called, its default shortcut, and what it does
/// (constitution principle 10). The command bar, the menus and the shortcut settings all read the
/// same list of these.
public struct Command: Identifiable, Sendable {
    public typealias Handler = @MainActor @Sendable (LifeboatModel, CommandContext) async throws -> Void
    public typealias Availability = @MainActor @Sendable (LifeboatModel, CommandContext) -> Bool

    public var descriptor: CommandDescriptor
    /// False for the command that opens the command bar itself: it is not offered inside it.
    public var showsInCommandBar: Bool
    /// Whether the command can do anything right now. Menus grey it out and the command bar leaves
    /// it out while this is false. A feature that is switched off is handled separately.
    public var isAvailable: Availability
    /// Nil for a command a later feature has described but not yet given a handler.
    public var handler: Handler?

    public var id: String { descriptor.id }

    public init(_ descriptor: CommandDescriptor, showsInCommandBar: Bool = true,
                isAvailable: @escaping Availability = { _, _ in true }, handler: Handler?) {
        self.descriptor = descriptor
        self.showsInCommandBar = showsInCommandBar
        self.isAvailable = isAvailable
        self.handler = handler
    }
}

/// Every command in the app, each registered once.
public struct CommandRegistry: Sendable {
    public private(set) var commands: [Command] = []

    public init(commands: [Command] = []) {
        for command in commands { register(command) }
    }

    /// Adds a command, or replaces the one with the same id, keeping its place in the list.
    public mutating func register(_ command: Command) {
        if let index = commands.firstIndex(where: { $0.id == command.id }) {
            commands[index] = command
        } else {
            commands.append(command)
        }
    }

    /// Gives a handler to a command that is already described (one registered through the catalog).
    /// Returns false when there is no such command.
    @discardableResult
    public mutating func setHandler(for id: String, isAvailable: Command.Availability? = nil,
                                    _ handler: @escaping Command.Handler) -> Bool {
        guard let index = commands.firstIndex(where: { $0.id == id }) else { return false }
        commands[index].handler = handler
        if let isAvailable { commands[index].isAvailable = isAvailable }
        return true
    }

    public mutating func remove(_ id: String) {
        commands.removeAll { $0.id == id }
    }

    public func command(_ id: String) -> Command? { commands.first { $0.id == id } }

    /// The commands as the shortcut settings need them.
    public var catalog: CommandCatalog { CommandCatalog(commands: commands.map(\.descriptor)) }

    /// Brings the list in line with a catalog: descriptions are updated, commands the catalog adds
    /// are listed without a handler until one is supplied, and commands it leaves out go.
    public mutating func adopt(_ catalog: CommandCatalog) {
        var next: [Command] = []
        for descriptor in catalog.commands {
            if var existing = command(descriptor.id) {
                existing.descriptor = descriptor
                next.append(existing)
            } else if var standard = StandardCommands.command(descriptor.id) {
                standard.descriptor = descriptor
                next.append(standard)
            } else {
                next.append(Command(descriptor, handler: nil))
            }
        }
        commands = next
    }

    /// Every command this package knows, with its handler.
    public static var standard: CommandRegistry {
        CommandRegistry(commands: CommandCatalog.standard.commands.map { descriptor in
            StandardCommands.command(descriptor.id) ?? Command(descriptor, handler: nil)
        })
    }
}

/// A command as a menu or the shortcut settings show it.
public struct CommandRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var category: String
    public var shortcut: Shortcut?
    public var module: FeatureModule?
    /// False while the command's feature is switched off, it has nothing to act on, or it has no handler.
    public var isEnabled: Bool
}
