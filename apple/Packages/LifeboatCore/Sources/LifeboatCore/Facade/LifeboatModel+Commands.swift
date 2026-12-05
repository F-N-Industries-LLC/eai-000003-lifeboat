import BrowserDriverKit
import Foundation

// Running commands: by id (menus, the command bar) and by shortcut. What each command does is in
// `StandardCommands` below, one entry per command of `CommandCatalog.standard`.

public extension LifeboatModel {
    /// Runs a command. Throws when there is no such command, its feature is switched off, or it
    /// has nothing to act on right now.
    func perform(_ commandID: String, context: CommandContext = .none) async throws {
        guard let command = commands.command(commandID) else {
            // The id is written only when it is a registered one, so this line says `unknown`.
            diagnostics.record(.commandFailed, DiagnosticField(.command, .command(commandID)), DiagnosticField(.kind, .code("commandNotFound")))
            throw LifeboatError.commandNotFound(commandID)
        }
        if let module = command.descriptor.module, !document.settings.isEnabled(module) {
            diagnostics.record(.commandFailed, DiagnosticField(.command, .command(commandID)), DiagnosticField(.kind, .code("moduleDisabled")))
            throw LifeboatError.moduleDisabled(module)
        }
        guard let handler = command.handler, command.isAvailable(self, context) else {
            diagnostics.record(.commandFailed, DiagnosticField(.command, .command(commandID)), DiagnosticField(.kind, .code("commandUnavailable")))
            throw LifeboatError.commandUnavailable(command.descriptor.title)
        }
        do {
            try await handler(self, context)
        } catch {
            diagnostics.record(.commandFailed, DiagnosticField(.command, .command(commandID)), DiagnosticField(.kind, .code(DiagnosticCode(kindOf: error))))
            throw error
        }
        diagnostics.record(.commandRun, DiagnosticField(.command, .command(commandID)))
        refresh()
    }

    /// Runs the command a pressed shortcut is bound to. Returns false when no command is bound to
    /// it (or two are, which settings show as a conflict), so the key can go on to whoever is next.
    /// A command that fails says why in `lastError`. A command that has nothing to act on right
    /// now (Undo with nothing to undo, Pin with no tab in front) takes the key and does nothing,
    /// as a dimmed menu item would.
    @discardableResult
    func handleShortcut(_ shortcut: Shortcut) async -> Bool {
        guard let descriptor = shortcuts.command(for: shortcut) else { return false }
        guard canPerform(descriptor.id) else { return true }
        await run { try await self.perform(descriptor.id) }
        return true
    }

    /// Whether a command can run now: its feature is on, it has a handler, and it has something to act on.
    func canPerform(_ commandID: String, context: CommandContext = .none) -> Bool {
        guard let command = commands.command(commandID), command.handler != nil else { return false }
        if let module = command.descriptor.module, !document.settings.isEnabled(module) { return false }
        return command.isAvailable(self, context)
    }

    /// Every command with its title, category, the shortcut in force and whether it can run now:
    /// what the menus and the shortcut settings list.
    var commandRows: [CommandRow] { commandRows(for: .none) }

    /// The same list for a context menu: `context` names the tab, item or Space that was clicked.
    func commandRows(for context: CommandContext) -> [CommandRow] {
        let settings = document.settings
        let table = shortcuts
        return commands.commands.map { command in
            let moduleOn = command.descriptor.module.map(settings.isEnabled) ?? true
            return CommandRow(id: command.id, title: command.descriptor.title, category: command.descriptor.category,
                              shortcut: table.binding(for: command.id)?.shortcut, module: command.descriptor.module,
                              isEnabled: moduleOn && command.handler != nil && command.isAvailable(self, context))
        }
    }

    /// A name for a new Space that no Space has yet: "New Space", "New Space 2", ...
    internal var unusedSpaceName: String {
        let taken = Set(document.spaces.map { $0.name.lowercased() })
        if !taken.contains("new space") { return "New Space" }
        var number = 2
        while taken.contains("new space \(number)") { number += 1 }
        return "New Space \(number)"
    }

    /// The tab a command acts on: the one its caller named, else the one the user is looking at,
    /// if Lifeboat lists it.
    internal func commandTab(_ context: CommandContext) -> LiveTab? {
        if let ref = context.tab { return session.tab(ref) }
        if let item = context.item { return session.tab(linkedTo: item) }
        guard let current = currentTab, current.isListed else { return nil }
        return session.tab(current.ref)
    }

    /// The item a command acts on: the one named, else the item the current tab belongs to.
    internal func commandItem(_ context: CommandContext) -> Item? {
        if let id = context.item { return document.item(id) }
        return commandTab(context)?.itemId.flatMap { document.item($0) }
    }

    internal func commandPlayer(_ context: CommandContext) -> MediaPlayer? {
        if let ref = context.tab ?? currentTab?.ref, let match = mediaPlayers.first(where: { $0.tab == ref }) { return match }
        if context.tab != nil { return nil }
        return mediaPlayers.first(where: \.isPlaying) ?? mediaPlayers.first
    }
}

/// What every command of the app does. Each id of `CommandCatalog.standard` appears here once.
enum StandardCommands {
    private typealias ID = CommandCatalog.ID

    static func command(_ id: String) -> Command? {
        guard let descriptor = CommandCatalog.standard.command(id) else { return nil }
        return build(descriptor)
    }

    private static func make(_ descriptor: CommandDescriptor, showsInCommandBar: Bool = true,
                             when isAvailable: @escaping Command.Availability = { _, _ in true },
                             _ handler: @escaping Command.Handler) -> Command {
        Command(descriptor, showsInCommandBar: showsInCommandBar, isAvailable: isAvailable, handler: handler)
    }

    private static func build(_ descriptor: CommandDescriptor) -> Command? {
        let id = descriptor.id
        for number in 1...9 where id == ID.spaceSwitch(number) {
            // In the command bar each Space has its own "Switch to" row, so these stay out of it.
            return make(descriptor, showsInCommandBar: false, when: { model, _ in model.spaces.count >= number }) { model, _ in
                try await model.activateSpace(number: number)
            }
        }
        switch id {
        // Command bar
        case ID.commandBarOpen:
            return make(descriptor, showsInCommandBar: false) { model, _ in await model.openCommandBar() }

        // Sidebar
        case ID.sidebarToggle:
            return make(descriptor) { model, _ in model.toggleSidebar() }
        case ID.sidebarClear:
            // With more than a handful of tabs it first says how many it will archive (X9 item 4).
            return make(descriptor, when: { model, context in (context.space ?? model.activeSpaceID) != nil }) { model, context in
                try await model.requestClear(in: context.space)
            }
        case ID.sidebarDockLeft:
            return make(descriptor, when: { model, _ in model.settings.sidebarMode != .dockedLeft }) { model, _ in
                try model.setSidebarMode(.dockedLeft)
            }
        case ID.sidebarDockRight:
            return make(descriptor, when: { model, _ in model.settings.sidebarMode != .dockedRight }) { model, _ in
                try model.setSidebarMode(.dockedRight)
            }
        case ID.sidebarFloat:
            return make(descriptor, when: { model, _ in model.settings.sidebarMode != .floating }) { model, _ in
                try model.setSidebarMode(.floating)
            }
        case ID.sidebarNewFolder:
            return make(descriptor, when: { model, context in (context.space ?? model.activeSpaceID) != nil }) { model, context in
                let name = context.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                try model.createFolder(named: name.isEmpty ? "New folder" : name, in: context.item, space: context.space)
            }

        // Spaces
        case ID.spaceNext:
            return make(descriptor, when: { model, _ in model.spaces.count > 1 }) { model, _ in try await model.activateNextSpace() }
        case ID.spacePrevious:
            return make(descriptor, when: { model, _ in model.spaces.count > 1 }) { model, _ in try await model.activatePreviousSpace() }
        case ID.spaceNew:
            // Makes the Space at once, switches to it and asks the UI for its editor, where the
            // user names it. Undo removes it again.
            return make(descriptor) { model, context in
                let name = context.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let space = try model.createSpace(name: name.isEmpty ? model.unusedSpaceName : name)
                try? await model.activateSpace(space.id)
                model.panel = .spaceEditor(space.id)
            }
        case ID.spaceEdit:
            return make(descriptor, when: { model, context in (context.space ?? model.activeSpaceID) != nil }) { model, context in
                guard let space = context.space ?? model.activeSpaceID else { throw LifeboatError.spaceNotFound }
                model.panel = .spaceEditor(space)
            }
        case ID.spaceDelete:
            return make(descriptor, when: { model, context in (context.space ?? model.activeSpaceID) != nil }) { model, context in
                guard let space = context.space ?? model.activeSpaceID else { throw LifeboatError.spaceNotFound }
                try await model.deleteSpace(space)
            }

        // The current tab
        case ID.tabPin:
            return make(descriptor, when: { model, context in
                guard let tab = model.commandTab(context) else { return false }
                return tab.itemId == nil && tab.spaceId != nil && !tab.isInMiniWindow
            }) { model, context in
                guard let tab = model.commandTab(context) else { throw LifeboatError.noCurrentTab }
                try model.pinTab(tab.ref)
            }
        case ID.tabUnpin:
            return make(descriptor, when: { model, context in model.commandItem(context).map { $0.kind != .folder } ?? false }) { model, context in
                guard let item = model.commandItem(context) else { throw LifeboatError.itemNotFound }
                try model.unpinItem(item.id)
            }
        case ID.tabClose:
            return make(descriptor, when: { model, context in model.commandTab(context) != nil }) { model, context in
                guard let tab = model.commandTab(context) else { throw LifeboatError.noCurrentTab }
                try await model.closeTab(tab.ref)
            }
        case ID.tabAddToFavorites:
            return make(descriptor, when: { model, context in
                guard let tab = model.commandTab(context) else { return false }
                return tab.itemId == nil && !tab.isInMiniWindow
            }) { model, context in
                guard let tab = model.commandTab(context) else { throw LifeboatError.noCurrentTab }
                try model.addFavorite(fromTab: tab.ref)
            }
        case ID.tabReturnToPinnedAddress:
            return make(descriptor, when: { model, context in
                guard let item = model.commandItem(context), let tab = model.session.tab(linkedTo: item.id), let pinned = item.url
                else { return false }
                return AddressNormalizer.normalize(tab.url) != AddressNormalizer.normalize(pinned)
            }) { model, context in
                guard let item = model.commandItem(context) else { throw LifeboatError.itemNotFound }
                try await model.returnToPinnedAddress(item.id)
            }
        case ID.tabMoveToSpace:
            return make(descriptor, when: { model, context in
                guard let tab = model.commandTab(context) else { return false }
                return !tab.isInMiniWindow && model.spaces.count > 1
            }) { model, context in
                guard let tab = model.commandTab(context) else { throw LifeboatError.noCurrentTab }
                if let space = context.space {
                    try await model.moveTab(tab.ref, toSpace: space)
                } else {
                    model.panel = .spacePicker(.moveTab(tab.ref))
                }
            }

        // Quick keys
        case ID.tabCopyURL:
            return make(descriptor, when: { model, _ in model.currentTab != nil }) { model, _ in try await model.copyCurrentTabAddress() }
        case ID.tabCopyMarkdownLink:
            return make(descriptor, when: { model, _ in model.currentTab != nil }) { model, _ in try await model.copyCurrentTabAsMarkdownLink() }
        case ID.tabSwitchToPrevious:
            return make(descriptor, when: { model, _ in model.recentlyUsedTabs.count > 1 }) { model, _ in try await model.switchToPreviousTab() }

        // Mini window
        case ID.miniWindowNew:
            return make(descriptor, when: { model, _ in model.miniWindowSettings.isEnabled && model.miniWindowSettings.browser != nil }) { model, _ in
                try model.beginNewMiniWindow()
            }
        case ID.miniWindowOpenInSpace:
            return make(descriptor, when: { model, _ in !model.miniWindows.isEmpty && !model.spaces.isEmpty }) { model, context in
                guard let mini = context.window.flatMap({ ref in model.miniWindows.first { $0.window == ref } }) ?? model.frontMiniWindow
                else { throw LifeboatError.miniWindowNotFound }
                if let space = context.space {
                    try await model.openMiniWindowInSpace(mini.window, space: space)
                } else {
                    model.panel = .spacePicker(.openMiniWindow(mini.window))
                }
            }

        // Archive
        case ID.archiveOpen:
            return make(descriptor) { model, _ in
                model.panel = .archive
                await model.reloadArchive()
            }
        case ID.archiveRunCheck:
            return make(descriptor) { model, _ in await model.runAutoArchive() }
        case ID.archiveClear:
            // Only asks: nothing is removed until the user confirms.
            return make(descriptor) { model, _ in
                try await model.requestClearArchive()
                model.panel = .archive
            }

        // Lifeboat
        case ID.settingsOpen:
            return make(descriptor) { model, _ in model.panel = .settings(nil) }
        case ID.shortcutsOpen:
            return make(descriptor) { model, _ in model.panel = .settings(.shortcuts) }
        case ID.browsersOpen:
            return make(descriptor) { model, _ in model.panel = .settings(.browsers) }
        case ID.routingOpen:
            return make(descriptor) { model, _ in model.panel = .settings(.routing) }
        case ID.pairingOpen:
            return make(descriptor) { model, _ in model.panel = .settings(.pairing) }
        case ID.browserMakeDefault:
            return make(descriptor, when: { model, _ in model.defaultBrowser.status != .isDefault }) { model, _ in
                try await model.makeDefaultBrowser()
            }
        case ID.editUndo:
            return make(descriptor, when: { model, _ in model.canUndo }) { model, _ in try await model.undo() }

        // Backup and import: the UI shows the panel, which drives the flow.
        case ID.backupExport:
            return make(descriptor) { model, _ in model.panel = .backupExport }
        case ID.backupImport:
            return make(descriptor) { model, _ in model.panel = .backupImport }
        case ID.arcImportStart:
            return make(descriptor) { model, _ in model.panel = .arcImport }

        // Boosts
        case ID.boostsDisableAll:
            return make(descriptor, when: { model, _ in model.boosts.contains(where: \.enabled) }) { model, _ in
                try await model.setAllBoostsEnabled(false)
            }
        case ID.boostsEnableAll:
            return make(descriptor, when: { model, _ in model.boosts.contains { !$0.enabled } }) { model, _ in
                try await model.setAllBoostsEnabled(true)
            }

        // Media: the tab named, else the one that is playing.
        case ID.mediaPlayPause:
            return make(descriptor, when: { model, context in model.commandPlayer(context) != nil }) { model, context in
                guard let player = model.commandPlayer(context) else { throw LifeboatError.commandUnavailable(descriptor.title) }
                try await model.controlMedia(player.id, .toggle)
            }
        case ID.mediaNext:
            return make(descriptor, when: { model, context in model.commandPlayer(context)?.hasNext ?? false }) { model, context in
                guard let player = model.commandPlayer(context) else { throw LifeboatError.commandUnavailable(descriptor.title) }
                try await model.controlMedia(player.id, .next)
            }
        case ID.mediaPrevious:
            return make(descriptor, when: { model, context in model.commandPlayer(context)?.hasPrevious ?? false }) { model, context in
                guard let player = model.commandPlayer(context) else { throw LifeboatError.commandUnavailable(descriptor.title) }
                try await model.controlMedia(player.id, .previous)
            }
        case ID.mediaMute:
            return make(descriptor, when: { model, context in model.commandPlayer(context) != nil }) { model, context in
                guard let player = model.commandPlayer(context) else { throw LifeboatError.commandUnavailable(descriptor.title) }
                try await model.controlMedia(player.id, player.isMuted ? .unmute : .mute)
            }

        case ID.mediaJump:
            return make(descriptor, when: { model, context in model.commandPlayer(context)?.tab != nil }) { model, context in
                guard let player = model.commandPlayer(context) else { throw LifeboatError.commandUnavailable(descriptor.title) }
                try await model.jumpToMedia(player.id)
            }
        case ID.mediaPictureInPicture:
            return make(descriptor, when: { model, context in model.commandPlayer(context)?.canPictureInPicture ?? false }) { model, context in
                guard let player = model.commandPlayer(context) else { throw LifeboatError.commandUnavailable(descriptor.title) }
                try await model.controlMedia(player.id, .pictureInPicture)
            }

        // Split View
        case ID.splitWith:
            // With the partner named the two are split at once; otherwise the UI is asked for a
            // tab picker, which `chooseTab` finishes.
            return make(descriptor, when: { model, context in
                guard let ref = context.tab ?? model.currentTab?.ref else { return false }
                return !model.splitCandidates(for: ref).isEmpty
            }) { model, context in
                guard let ref = context.tab ?? model.currentTab?.ref else { throw LifeboatError.noCurrentTab }
                if let other = context.otherTab {
                    try await model.splitTabs(ref, with: other)
                } else {
                    model.panel = .tabPicker(.splitWith(ref))
                }
            }
        case ID.splitRemove:
            return make(descriptor, when: { model, context in
                guard let ref = context.tab ?? model.currentTab?.ref else { return false }
                return model.tabDetails[ref]?.splitWith != nil
            }) { model, context in
                guard let ref = context.tab ?? model.currentTab?.ref else { throw LifeboatError.noCurrentTab }
                try await model.removeSplit(ref)
            }
        case ID.splitSwap:
            return make(descriptor, when: { model, context in
                guard let ref = context.tab ?? model.currentTab?.ref else { return false }
                return model.tabDetails[ref]?.splitWith != nil
            }) { model, context in
                guard let ref = context.tab ?? model.currentTab?.ref else { throw LifeboatError.noCurrentTab }
                try await model.swapSplit(ref)
            }

        // Build document section X
        case ID.sidebarToggleCompact:
            return make(descriptor) { model, _ in try model.toggleCompactSidebar() }
        case ID.sidebarSelectAll:
            return make(descriptor, when: { model, context in
                guard let space = context.space ?? model.activeSpaceID else { return false }
                return !model.session.openTabs(in: space).isEmpty
            }) { model, context in
                model.selectAllOpenTabs(in: context.space)
            }
        case ID.tabTogglePin:
            return make(descriptor, when: { model, context in
                guard let tab = model.commandTab(context) else { return false }
                return tab.itemId != nil || (tab.spaceId != nil && !tab.isInMiniWindow)
            }) { model, context in
                guard let tab = model.commandTab(context) else { throw LifeboatError.noCurrentTab }
                try model.togglePin(tab.ref)
            }
        case ID.tabNextInSpace:
            return make(descriptor, when: { model, _ in model.canStepTabInSpace }) { model, _ in try await model.activateNextTabInSpace() }
        case ID.tabPreviousInSpace:
            return make(descriptor, when: { model, _ in model.canStepTabInSpace }) { model, _ in try await model.activatePreviousTabInSpace() }
        case ID.tabShowRecent:
            return make(descriptor, when: { model, _ in
                model.recentTabPicker != nil || model.session.allTabs.count > 1
                    || (model.session.allTabs.count == 1 && model.currentTab == nil)
            }) { model, _ in
                try model.showRecentTabs()
            }
        case ID.tabOpenInBrowser:
            // With a browser named the tab opens there at once; without one the choices are shown.
            return make(descriptor, when: { model, context in
                guard let tab = model.commandTab(context) else { return false }
                return !model.openWithChoices(for: .tab(tab.ref), includingMiniWindow: false).isEmpty
            }) { model, context in
                guard let tab = model.commandTab(context) else { throw LifeboatError.noCurrentTab }
                if let browser = context.browser {
                    let target: OpenWithTarget = context.profile.map { .profile(browser: browser, directory: $0) } ?? .browser(browser)
                    try await model.open(.tab(tab.ref), with: target)
                } else {
                    try model.beginOpenWith(.tab(tab.ref), includingMiniWindow: false)
                }
            }
        case ID.importBookmarks:
            return make(descriptor) { model, _ in model.showAuxiliaryPanel(.bookmarksImport) }
        case ID.helpGuide:
            return make(descriptor) { model, _ in try model.showGuide() }
        case ID.helpRevealLog:
            return make(descriptor) { model, _ in try model.revealDiagnosticsLog() }

        default:
            return nil
        }
    }
}
