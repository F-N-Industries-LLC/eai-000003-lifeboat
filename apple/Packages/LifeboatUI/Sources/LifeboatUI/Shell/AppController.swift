import AppKit
import BrowserDrivers
import BrowserDriverKit
import LifeboatCore

/// The running app, apart from `NSApplication` itself: the model, the sidebar's window, the
/// command bar, the windows the model asks for, the hot keys, the menus and the link receiver,
/// each following the model. Demo mode, the snapshot harness and the tests build the same object
/// on pretend browsers.
@MainActor
public final class AppController {
    /// What the controller touches outside its own windows.
    public struct Options: Sendable {
        /// Windows take the keyboard and the app comes forward when a window needs it.
        public var activates = true
        /// Follow which app is in front (hot key scope, the active Space following the browser).
        public var watchesFrontmostApp = true
        public var installsMainMenu = true
        public var installsStatusItem = true
        /// Follow the Dock icon setting.
        public var appliesActivationPolicy = true
        /// Turn two-finger swipes over the sidebar into Space switches.
        public var monitorsScrolling = true
        /// Watch clicks, keys and the pointer: closing the folder preview, edge reveal.
        public var watchesEvents = true
        /// Write outside the data folder: the browsers' native-messaging manifests, and the update
        /// check. Off for `--data-directory`, which must leave the Mac as it found it.
        public var changesSystem = true

        public init() {}

        /// Windows only: nothing outside them is touched. For the snapshot harness and the tests.
        public static var windowsOnly: Options {
            var options = Options()
            options.activates = false
            options.watchesFrontmostApp = false
            options.installsMainMenu = false
            options.installsStatusItem = false
            options.appliesActivationPolicy = false
            options.monitorsScrolling = false
            options.watchesEvents = false
            return options
        }
    }

    public let services: AppServices
    public let options: Options
    public var model: LifeboatModel { services.model }
    public let frontmost: FrontmostApp
    public let toasts: ToastCenter
    public let sidebarState: SidebarViewState
    public let sidebar: SidebarPanelController
    public let commandBar: CommandBarPanelController
    public let panels: PanelRouter
    public let shortcuts: GlobalShortcutController
    public let menus: MenuController
    public let links: LinkReceiver
    /// Starting at login, file choosers, Accessibility, the Cmd+T tap, manifests, updates.
    public let system: SystemServices
    /// The first-launch setup window.
    public let setupWindow: SetupWindowController
    /// The command bar taking over Cmd+T in a connected browser.
    public let newTab: NewTabTakeover
    /// What the import and backup windows do besides calling the model.
    public let imports: ImportCoordinator
    /// The bookmarks and search-spaces import windows.
    public let auxiliary: AuxiliaryWindowController
    /// The settings window.
    public let settings: SettingsWindowController
    /// The one-time question when an extension asks to pair.
    public let pairingPrompt: PairingPromptController
    /// The controls on a live mini window.
    public let miniWindowBar: MiniWindowBarController
    /// A collapsed folder's items, shown when the pointer rests on it (X5 item 3).
    public let folderPreview: FolderPreviewController
    /// The recent-tab picker (X9 item 1).
    public let recentTabs: RecentTabPickerController
    /// The Open With chooser, when asked for outside the command bar (X3).
    public let openWith: OpenWithChooserController
    /// Showing the sidebar from the screen's edge (X5 item 8).
    public let edgeReveal: EdgeRevealController
    /// The stand-in browser window of demo mode, which the docked sidebar follows.
    public private(set) var demoBrowser: DemoBrowserWindow?

    private var loops: [ObservationLoop] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isStarted = false

    public init(services: AppServices, options: Options = Options(), links: LinkReceiver? = nil) {
        self.services = services
        self.options = options
        let model = services.model
        frontmost = FrontmostApp()
        toasts = ToastCenter(model: model)
        sidebarState = SidebarViewState(model: model, toasts: toasts)
        sidebar = SidebarPanelController(model: model, follower: services.follower, screens: services.screens,
                                         state: sidebarState, processIdentifier: services.processIdentifier)
        commandBar = CommandBarPanelController(model: model, screens: services.screens)
        commandBar.takesKeyboard = options.activates
        panels = PanelRouter(model: model, screens: services.screens)
        panels.activates = options.activates
        shortcuts = GlobalShortcutController(model: model, registrar: services.hotKeys, frontmost: frontmost)
        menus = MenuController(model: model)
        self.links = links ?? LinkReceiver()
        let system = services.system ?? Self.pretendSystem(for: model)
        self.system = system
        setupWindow = SetupWindowController(model: model, system: system, screens: services.screens)
        setupWindow.activates = options.activates
        newTab = NewTabTakeover(model: model, trust: system.accessibility, taps: system.keyTaps, frontmost: frontmost)
        imports = ImportCoordinator(model: model, system: system)
        auxiliary = AuxiliaryWindowController(model: model, imports: imports, screens: services.screens)
        auxiliary.activates = options.activates
        settings = SettingsWindowController(
            context: SettingsContext(model: model, system: system, newTab: newTab, sidebar: sidebar, imports: imports,
                                     hotKeys: shortcuts),
            screens: services.screens)
        settings.activates = options.activates
        pairingPrompt = PairingPromptController(model: model, screens: services.screens)
        pairingPrompt.activates = options.activates
        miniWindowBar = MiniWindowBarController(model: model, screens: services.screens, frontmost: frontmost)
        folderPreview = FolderPreviewController(model: model, state: sidebarState, screens: services.screens)
        recentTabs = RecentTabPickerController(model: model, screens: services.screens)
        recentTabs.takesKeyboard = options.activates
        openWith = OpenWithChooserController(model: model, screens: services.screens)
        openWith.takesKeyboard = options.activates
        edgeReveal = EdgeRevealController(model: model, sidebar: sidebar, trust: system.accessibility,
                                          screens: services.screens, installsMonitors: options.watchesEvents)
        registerScreens()
        menus.onContinueSetup = { [weak setupWindow] in setupWindow?.show() }
    }

    /// The windows this layer adds to the panel router: the Arc import, and backup import and export.
    private func registerScreens() {
        let imports = self.imports
        // Settings is a window of its own that stays open beside the panels: the router hands the
        // request over and lets the panel go.
        panels.register(.settings) { [weak self] _, panel in
            if case .settings(let pane) = panel { self?.settings.show(SettingsSection(pane)) }
            return nil
        }
        panels.register(.arcImport) { model, _ in
            PanelPresentation(title: "Import from Arc", size: ArcImportView.size, style: .window(resizable: false, frameKey: nil)) {
                ArcImportView(model: model, imports: imports)
            }
        }
        panels.register(.backupImport) { model, _ in
            PanelPresentation(title: "Import a Backup", size: BackupImportView.size, style: .window(resizable: false, frameKey: nil)) {
                BackupImportView(model: model, imports: imports)
            }
        }
        panels.register(.backupExport) { model, _ in
            PanelPresentation(title: "Export a Backup", size: BackupExportView.size, style: .window(resizable: false, frameKey: nil)) {
                BackupExportView(model: model, imports: imports)
            }
        }
    }

    /// A system that changes nothing, for an AppServices made without one.
    private static func pretendSystem(for model: LifeboatModel) -> SystemServices {
        let home = model.store.documentURL.deletingLastPathComponent().appendingPathComponent("PretendHome", isDirectory: true)
        return .pretend(home: home, store: model.store, log: OpenedURLLog())
    }

    /// Starts everything following the model. The model itself is started by whoever made it.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        if options.installsMainMenu { menus.installMainMenu() }
        if options.installsStatusItem { menus.installStatusItem() }
        if options.appliesActivationPolicy {
            loops.append(ObservationLoop { [weak self] in self?.applyActivationPolicy() })
        }
        if let demo = services.demo {
            if options.activates { startDemoBrowser(demo) }
            if options.watchesFrontmostApp { watchDemoFrontmost() }
        } else if options.watchesFrontmostApp {
            watchFrontmostApp()
        }
        sidebar.start(monitorsScrolling: options.monitorsScrolling)
        commandBar.start()
        panels.start()
        shortcuts.start()
        newTab.start()
        setupWindow.start()
        auxiliary.start()
        pairingPrompt.start()
        miniWindowBar.start()
        folderPreview.start(watchesEvents: options.watchesEvents)
        recentTabs.start()
        openWith.start()
        edgeReveal.start()
        if options.appliesActivationPolicy {
            loops.append(ObservationLoop { [weak self] in self?.applyAppearance() })
        }
        if services.demo == nil, options.changesSystem {
            system.nativeHost.installIfWanted(pairingEnabled: model.isEnabled(.pairing))
            system.updates?.start(model: model)
        }
        links.attach(model)
    }

    /// Stops following, closes the windows, lets go of the hot keys and writes what is unsaved.
    public func stop() async {
        guard isStarted else { return }
        isStarted = false
        for loop in loops { loop.cancel() }
        loops.removeAll()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        shortcuts.stop()
        newTab.stop()
        setupWindow.stop()
        auxiliary.stop()
        pairingPrompt.stop()
        miniWindowBar.stop()
        folderPreview.stop()
        recentTabs.stop()
        openWith.stop()
        edgeReveal.stop()
        settings.close()
        system.updates?.stop()
        sidebar.stop()
        commandBar.stop()
        panels.stop()
        menus.uninstall()
        links.uninstall()
        demoBrowser?.close()
        demoBrowser = nil
        if let demo = services.demo {
            await demo.tearDown()
        } else {
            await model.shutDown()
        }
    }

    // MARK: The Dock icon

    /// With the Dock icon hidden, Lifeboat lives in the menu bar only.
    private func applyActivationPolicy() {
        let wanted: NSApplication.ActivationPolicy = model.setup.hidesDockIcon ? .accessory : .regular
        guard let app = NSApp, app.activationPolicy() != wanted else { return }
        app.setActivationPolicy(wanted)
    }

    /// The appearance chosen in settings: the system's, or always light or dark.
    private func applyAppearance() {
        let wanted: NSAppearance?
        switch model.settings.appearance {
        case .system: wanted = nil
        case .light: wanted = NSAppearance(named: .aqua)
        case .dark: wanted = NSAppearance(named: .darkAqua)
        }
        guard let app = NSApp, app.appearance?.name != wanted?.name else { return }
        app.appearance = wanted
    }

    // MARK: Demo mode

    /// The stand-in browser window: the docked sidebar follows it, and while it has the keyboard
    /// the pretend browser of the active Space counts as the app in front.
    private func startDemoBrowser(_ demo: DemoWorld) {
        let window = DemoBrowserWindow(world: demo, screens: services.screens)
        window.onBecomeKey = { [weak self] in
            guard let self, let browser = self.model.activeSpace?.homeBrowser,
                  let driver = demo.driver(for: browser) else { return }
            self.frontmost.bundleIdentifier = driver.descriptor.bundleIdentifier
            self.model.noteFrontmostBrowser(browser)
        }
        // The follower starts from a fixed frame; once docked, the stand-in says where it really is.
        sidebar.onDockingChange = { [weak window] docking in
            if docking == .docked { window?.reportFrame() }
        }
        window.show()
        demoBrowser = window
    }

    /// In demo mode only the demo's own windows count: the shortcuts of the user's real browsers
    /// are never taken, and a real browser coming forward changes nothing in the pretend world.
    private func watchDemoFrontmost() {
        let center = NotificationCenter.default
        observers.append((center, center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontmost.isLifeboat = true }
        }))
        observers.append((center, center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.frontmost.isLifeboat = false
                self?.frontmost.bundleIdentifier = nil
            }
        }))
        frontmost.isLifeboat = NSApp?.isActive ?? false
    }

    // MARK: Which app is in front

    private func watchFrontmostApp() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundle = app?.bundleIdentifier
                let isOwn = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
                MainActor.assumeIsolated { self?.noteFrontmost(bundleIdentifier: bundle, isLifeboat: isOwn) }
            }))
        // After the Mac wakes, what the background check would have done while asleep is done now.
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return }
                    Task { await model.runHousekeeping() }
                }
            }))
        let current = NSWorkspace.shared.frontmostApplication
        noteFrontmost(bundleIdentifier: current?.bundleIdentifier,
                      isLifeboat: current?.processIdentifier == ProcessInfo.processInfo.processIdentifier)
    }

    /// Records the app in front. When it is a connected browser, the model is told, so the Space
    /// whose browser it is can become the active one.
    public func noteFrontmost(bundleIdentifier: String?, isLifeboat: Bool) {
        frontmost.isLifeboat = isLifeboat
        guard !isLifeboat else { return }
        guard frontmost.bundleIdentifier != bundleIdentifier else { return }
        frontmost.bundleIdentifier = bundleIdentifier
        guard let bundleIdentifier,
              let connection = model.connections.first(where: { $0.descriptor.bundleIdentifier == bundleIdentifier }),
              connection.isConnected else { return }
        model.noteFrontmostBrowser(connection.id)
    }
}
