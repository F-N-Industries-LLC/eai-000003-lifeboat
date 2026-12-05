import BrowserDriverKit
import Foundation

// Settings, feature switches and shortcuts.

public extension LifeboatModel {
    // MARK: Settings

    /// Changes settings. Only the keys the closure touches are stored, so everything else stays
    /// "never changed on this device" and a later Merge may still fill it from a file.
    func updateSettings(_ title: String = "Change settings", _ change: (inout Settings) -> Void) throws {
        try edit(title, options: .notUndoable) { change(&$0.settings) }
        refresh()
    }

    /// Puts one setting back to its default.
    func resetSetting(_ key: Settings.Key) throws {
        try updateSettings("Reset setting") { $0.reset(key) }
    }

    func setAppearance(_ appearance: Appearance) throws {
        try updateSettings { $0.appearance = appearance }
    }

    func setSidebarMode(_ mode: SidebarMode) throws {
        try updateSettings { $0.sidebarMode = mode }
    }

    /// The sidebar's width. Kept on this Mac only.
    func setSidebarWidth(_ width: Double) {
        store.updateDevice { $0.preferences["sidebarWidth"] = .double(SidebarDocking.clampedWidth(width)) }
        refresh()
    }

    func setCompactSidebar(_ compact: Bool) throws {
        try updateSettings { $0.compactSidebar = compact }
    }

    /// The browser mini windows open in. Nil means the first connected browser.
    func setMiniWindowBrowser(_ browser: BrowserID?) throws {
        try updateSettings {
            if let browser { $0.miniWindowBrowser = browser } else { $0.reset(.miniWindowBrowser) }
        }
    }

    func setSearchEngine(_ template: String) throws {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("%s"), AddressNormalizer.isWebAddress(trimmed) else {
            throw LifeboatError.invalidAddress(template)
        }
        try updateSettings { $0.searchEngine = trimmed }
    }

    // MARK: Modules

    func isEnabled(_ module: FeatureModule) -> Bool {
        document.settings.isEnabled(module)
    }

    /// Switches a feature on or off. Everything else keeps working: a feature that is off refuses
    /// its own intents with `LifeboatError.moduleDisabled`, its shortcuts stop firing, and its data
    /// stays where it is for when it is switched on again.
    func setModule(_ module: FeatureModule, enabled: Bool) throws {
        try updateSettings("Switch \(module.title) \(enabled ? "on" : "off")") { $0.setModule(module, enabled: enabled) }
        if module == .spaces || module == .sidebar { session.ensureActiveSpace() }
    }

    // MARK: Shortcuts

    /// The command a pressed shortcut runs, if any. Commands of features that are off never fire.
    func command(for shortcut: Shortcut) -> CommandDescriptor? {
        shortcuts.command(for: shortcut)
    }

    /// The commands that already use a shortcut, for warning before it is bound to `commandID`.
    func commandsUsing(_ shortcut: Shortcut, except commandID: String) -> [CommandDescriptor] {
        shortcuts.commands(using: shortcut, except: commandID)
    }

    /// Binds a command to a shortcut. Nil unbinds it.
    /// - Parameter replacingConflicts: when another command already uses the shortcut, true unbinds
    ///   that command; false refuses with `LifeboatError.shortcutInUse`.
    func setShortcut(_ shortcut: Shortcut?, for commandID: String, replacingConflicts: Bool = false) throws {
        guard catalog.command(commandID) != nil else { throw LifeboatError.invalidShortcut(commandID) }
        var losers: [CommandDescriptor] = []
        if let shortcut {
            losers = shortcuts.commands(using: shortcut, except: commandID)
            if !losers.isEmpty, !replacingConflicts { throw LifeboatError.shortcutInUse(losers.map(\.title)) }
        }
        try updateSettings("Change shortcut") { settings in
            settings.setStoredShortcut(shortcut?.description ?? "", for: commandID)
            for loser in losers { settings.setStoredShortcut("", for: loser.id) }
        }
    }

    /// Binds a command to a shortcut written in the stored form, such as `Ctrl+Alt+Space`.
    func setShortcut(string: String, for commandID: String, replacingConflicts: Bool = false) throws {
        guard let shortcut = Shortcut(string) else { throw LifeboatError.invalidShortcut(string) }
        try setShortcut(shortcut, for: commandID, replacingConflicts: replacingConflicts)
    }

    /// Puts one command back to its default shortcut.
    func resetShortcut(for commandID: String) throws {
        try updateSettings("Reset shortcut") { $0.setStoredShortcut(nil, for: commandID) }
    }

    /// Puts every command back to its default shortcut.
    func resetAllShortcuts() throws {
        try updateSettings("Reset shortcuts") { $0.reset(.shortcuts) }
    }
}
