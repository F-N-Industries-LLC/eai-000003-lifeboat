import AppKit
import LifeboatCore

/// Builds the app's menus from the command registry. Nothing here knows what a command does: a
/// menu item carries a command id, its title and shortcut come from the registry, and choosing it
/// runs the command through the model. A command added to the registry appears in the menus
/// without a change here.
@MainActor
public final class MenuController: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private let model: LifeboatModel
    private var statusItem: NSStatusItem?
    private var loop: ObservationLoop?
    private let statusMenu = NSMenu(title: "Lifeboat")
    /// Called by "Quit Lifeboat". The shell sets it; the default asks the app to terminate.
    public var onQuit: @MainActor () -> Void = { NSApp.terminate(nil) }
    /// Reopens the setup window. While setup was never finished, the status menu offers it first.
    public var onContinueSetup: (@MainActor () -> Void)?

    /// The category whose commands live in the application menu.
    static let applicationCategory = "Lifeboat"
    /// A category with fewer commands than this shares the Tools menu.
    static let ownMenuMinimum = 3
    /// What the status item shows first, in this order, when the registry has them.
    static let statusCommands = [
        CommandCatalog.ID.sidebarToggle, CommandCatalog.ID.commandBarOpen, CommandCatalog.ID.miniWindowNew,
    ]
    static let statusFooterCommands = [CommandCatalog.ID.archiveOpen, CommandCatalog.ID.settingsOpen]

    public init(model: LifeboatModel) {
        self.model = model
        super.init()
        statusMenu.delegate = self
        statusMenu.autoenablesItems = true
    }

    // MARK: Installing

    /// Sets the app's main menu and keeps it in line with the registry, the bindings and the Spaces.
    public func installMainMenu() {
        loop?.cancel()
        loop = ObservationLoop { [weak self] in
            guard let self else { return }
            NSApp.mainMenu = self.mainMenu()
        }
    }

    /// Puts Lifeboat's item in the menu bar.
    public func installStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "lifepreserver", accessibilityDescription: "Lifeboat")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Lifeboat"
            button.setAccessibilityLabel("Lifeboat")
        }
        item.menu = statusMenu
        statusItem = item
    }

    public func uninstall() {
        loop?.cancel()
        loop = nil
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    // MARK: The main menu

    /// The main menu: the application menu, Edit, one menu per group of commands, Window.
    public func mainMenu() -> NSMenu {
        let rows = model.commandRows
        let main = NSMenu(title: "Main Menu")

        // The application menu.
        let app = NSMenu(title: "Lifeboat")
        app.addItem(withTitle: "About Lifeboat", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        for row in rows where row.category == Self.applicationCategory && row.id != CommandCatalog.ID.editUndo {
            app.addItem(item(for: row))
        }
        app.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        services.submenu = servicesMenu
        NSApp?.servicesMenu = servicesMenu
        app.addItem(services)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Lifeboat", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        let quit = app.addItem(withTitle: "Quit Lifeboat", action: #selector(quit(_:)), keyEquivalent: "q")
        quit.target = self
        main.addItem(submenu(app))

        // Edit: Lifeboat's own Undo, and what a text field needs.
        let edit = NSMenu(title: "Edit")
        if let undo = rows.first(where: { $0.id == CommandCatalog.ID.editUndo }) {
            edit.addItem(item(for: undo))
            edit.addItem(.separator())
        }
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(edit))

        // The commands, by category, in the registry's order.
        let groups = Self.groups(rows)
        for group in groups.own {
            let menu = NSMenu(title: Self.menuTitle(for: group.category))
            for row in group.rows { menu.addItem(item(for: row)) }
            main.addItem(submenu(menu))
        }
        if !groups.shared.isEmpty {
            let tools = NSMenu(title: "Tools")
            for (index, group) in groups.shared.enumerated() {
                if index > 0 { tools.addItem(.separator()) }
                let header = NSMenuItem.sectionHeader(title: group.category)
                tools.addItem(header)
                for row in group.rows { tools.addItem(item(for: row)) }
            }
            main.addItem(submenu(tools))
        }

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp?.windowsMenu = window
        main.addItem(submenu(window))
        return main
    }

    struct Group: Equatable {
        var category: String
        var rows: [CommandRow]
    }

    /// The commands outside the application menu, grouped by category in the registry's order:
    /// the large groups, which get a menu each, and the small ones, which share Tools.
    static func groups(_ rows: [CommandRow]) -> (own: [Group], shared: [Group]) {
        var order: [String] = []
        var byCategory: [String: [CommandRow]] = [:]
        for row in rows where row.category != applicationCategory {
            if byCategory[row.category] == nil { order.append(row.category) }
            byCategory[row.category, default: []].append(row)
        }
        var own: [Group] = []
        var shared: [Group] = []
        for category in order {
            let group = Group(category: category, rows: byCategory[category] ?? [])
            if group.rows.count >= ownMenuMinimum { own.append(group) } else { shared.append(group) }
        }
        return (own, shared)
    }

    /// Categories are written as phrases ("Quick keys"); menu titles are capitalised ("Quick Keys").
    static func menuTitle(for category: String) -> String {
        category.split(separator: " ").map { word in
            word.first.map { String($0).uppercased() + word.dropFirst() } ?? ""
        }.joined(separator: " ")
    }

    // MARK: The status item's menu

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        fillStatusMenu(menu)
    }

    /// The status item's menu as it would open now.
    public func statusItemMenu() -> NSMenu {
        fillStatusMenu(statusMenu)
        return statusMenu
    }

    private func fillStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let rows = model.commandRows
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        if model.needsSetup, onContinueSetup != nil {
            let setup = NSMenuItem(title: "Continue Setup…", action: #selector(continueSetup(_:)), keyEquivalent: "")
            setup.target = self
            menu.addItem(setup)
            menu.addItem(.separator())
        }
        for id in Self.statusCommands {
            if let row = byID[id] { menu.addItem(item(for: row)) }
        }
        menu.addItem(.separator())

        // What is wrong, each with its one fix.
        let problems = model.connectionProblems
        for problem in problems {
            let line = NSMenuItem(title: problem.message, action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
            if let fix = problem.fix {
                let action = NSMenuItem(title: fix.title, action: #selector(fixProblem(_:)), keyEquivalent: "")
                action.target = self
                action.representedObject = problem.id
                action.indentationLevel = 1
                menu.addItem(action)
            }
        }
        if !problems.isEmpty { menu.addItem(.separator()) }

        // The Spaces.
        if !model.spaces.isEmpty {
            menu.addItem(NSMenuItem.sectionHeader(title: "Spaces"))
            for space in model.spaces {
                let entry = NSMenuItem(title: space.name, action: #selector(switchSpace(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = space.id
                entry.state = space.id == model.activeSpaceID ? .on : .off
                menu.addItem(entry)
            }
            if let new = byID[CommandCatalog.ID.spaceNew] { menu.addItem(item(for: new)) }
            menu.addItem(.separator())
        }

        if let offer = model.undoOffer, let undo = byID[CommandCatalog.ID.editUndo] {
            let entry = item(for: undo)
            entry.title = "Undo \(offer.title)"
            menu.addItem(entry)
        }
        for id in Self.statusFooterCommands {
            if let row = byID[id] { menu.addItem(item(for: row)) }
        }

        // Everything else the registry holds, by category.
        let all = NSMenuItem(title: "All Commands", action: nil, keyEquivalent: "")
        let allMenu = NSMenu(title: "All Commands")
        var order: [String] = []
        var grouped: [String: [CommandRow]] = [:]
        for row in rows {
            if grouped[row.category] == nil { order.append(row.category) }
            grouped[row.category, default: []].append(row)
        }
        for category in order {
            let sub = NSMenu(title: Self.menuTitle(for: category))
            for row in grouped[category] ?? [] { sub.addItem(item(for: row)) }
            allMenu.addItem(submenu(sub))
        }
        all.submenu = allMenu
        menu.addItem(all)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Lifeboat", action: #selector(quit(_:)), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: Items

    private func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// The menu item of a command: its title, its shortcut, and its id for when it is chosen.
    func item(for row: CommandRow) -> NSMenuItem {
        let item = NSMenuItem(title: title(for: row), action: #selector(runCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = row.id
        item.identifier = NSUserInterfaceItemIdentifier(row.id)
        if let shortcut = row.shortcut {
            let equivalent = HotKeyCode.menuEquivalent(for: shortcut)
            item.keyEquivalent = equivalent.key
            item.keyEquivalentModifierMask = equivalent.modifiers
        }
        return item
    }

    /// The registry's title, in menu capitals, with the things only the moment knows filled in:
    /// "Show Sidebar" or "Hide Sidebar", and the name of the Space a "Switch to Space 3" goes to.
    func title(for row: CommandRow) -> String {
        if row.id == CommandCatalog.ID.sidebarToggle {
            return model.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar"
        }
        if let number = Self.spaceNumber(of: row.id), model.spaces.indices.contains(number - 1) {
            return "Switch to \(model.spaces[number - 1].name)"
        }
        return row.title
    }

    /// 3 for `space.switch3`.
    static func spaceNumber(of commandID: String) -> Int? {
        let prefix = "space.switch"
        guard commandID.hasPrefix(prefix) else { return nil }
        return Int(commandID.dropFirst(prefix.count))
    }

    /// Every command id the menu holds, submenus included.
    public static func commandIDs(in menu: NSMenu) -> [String] {
        var ids: [String] = []
        for item in menu.items {
            if item.action == #selector(runCommand(_:)), let id = item.representedObject as? String { ids.append(id) }
            if let submenu = item.submenu { ids.append(contentsOf: commandIDs(in: submenu)) }
        }
        return ids
    }

    // MARK: Actions

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(runCommand(_:)), let id = menuItem.representedObject as? String {
            return model.canPerform(id)
        }
        return true
    }

    @objc func runCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        run(id)
    }

    /// Runs a command as its menu item would.
    public func run(_ commandID: String) {
        let model = self.model
        Task { await model.run { try await model.perform(commandID) } }
    }

    @objc private func switchSpace(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let space = model.spaces.first(where: { $0.id == raw }) else { return }
        let model = self.model
        Task { await model.run { try await model.activateSpace(space.id) } }
    }

    @objc private func fixProblem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let problem = model.connectionProblems.first(where: { $0.id == id }) else { return }
        let model = self.model
        Task {
            await model.run {
                // "No browser is connected" is fixed in the browsers pane; the rest fix themselves.
                if problem.browser == nil {
                    try await model.perform(CommandCatalog.ID.browsersOpen)
                } else {
                    try await model.performFix(for: problem)
                }
            }
        }
    }

    @objc private func continueSetup(_ sender: Any?) {
        onContinueSetup?()
    }

    @objc private func quit(_ sender: Any?) {
        onQuit()
    }
}
