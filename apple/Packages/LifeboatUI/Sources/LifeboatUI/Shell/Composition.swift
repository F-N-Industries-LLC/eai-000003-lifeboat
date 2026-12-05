import AppKit
import BrowserDrivers
import BrowserDriverKit
import LifeboatCore

/// How the app was asked to start.
public struct LaunchOptions: Equatable, Sendable {
    /// `--demo`: pretend browsers, invented data, a temporary folder, no permissions.
    public var isDemo = false
    /// `--demo --snapshot <directory>`: draw every scene into the directory and quit.
    public var snapshotDirectory: URL?
    /// `--only <prefix>` with `--snapshot`: draw only the scenes whose names start with one of
    /// the comma-separated prefixes.
    public var sceneFilter: [String] = []
    /// `--data-directory <folder>`: the real app on real browsers, but with its data in this
    /// folder instead of ~/Library/Application Support/Lifeboat, and without writing anything
    /// outside it (no native-messaging manifests in the browsers' folders, no update check). For
    /// trying Lifeboat out and for apple/scripts/live-smoke.sh; the user's own Lifeboat data is
    /// never read or changed.
    public var dataDirectory: URL?
    /// Set when the arguments could not be understood; the app says so and quits.
    public var problem: String?

    public init() {}

    /// Reads the process's arguments (without the program's own path).
    public init(arguments: [String]) {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--demo":
                isDemo = true
            case "--snapshot":
                index += 1
                guard index < arguments.count, !arguments[index].hasPrefix("--") else {
                    problem = "--snapshot needs a directory to write the pictures to."
                    return
                }
                let path = (arguments[index] as NSString).expandingTildeInPath
                snapshotDirectory = URL(fileURLWithPath: path, isDirectory: true)
            case "--data-directory":
                index += 1
                guard index < arguments.count, !arguments[index].hasPrefix("--") else {
                    problem = "--data-directory needs a folder for Lifeboat's data."
                    return
                }
                let path = (arguments[index] as NSString).expandingTildeInPath
                dataDirectory = URL(fileURLWithPath: path, isDirectory: true)
            case "--only":
                index += 1
                guard index < arguments.count, !arguments[index].hasPrefix("--") else {
                    problem = "--only needs the beginning of a scene's name."
                    return
                }
                sceneFilter = arguments[index].split(separator: ",").map(String.init)
            default:
                // Xcode and macOS add arguments of their own (-NSDocumentRevisionsDebugMode YES,
                // -ApplePersistenceIgnoreState YES, -psn_...). They are not Lifeboat's to judge.
                break
            }
            index += 1
        }
        if snapshotDirectory != nil, !isDemo {
            problem = "--snapshot draws the demo's data, so it needs --demo as well."
        } else if !sceneFilter.isEmpty, snapshotDirectory == nil {
            problem = "--only chooses scenes to draw, so it needs --snapshot as well."
        } else if dataDirectory != nil, isDemo {
            problem = "--data-directory is for the real app; the demo always uses a temporary folder."
        }
    }

    public static var current: LaunchOptions {
        LaunchOptions(arguments: Array(CommandLine.arguments.dropFirst()))
    }
}

/// The clipboard, through NSPasteboard.
public struct AppKitPasteboard: PasteboardWriter {
    private let name: NSPasteboard.Name

    public init(name: NSPasteboard.Name = .general) {
        self.name = name
    }

    @discardableResult
    public func write(_ text: String) -> Bool {
        let pasteboard = NSPasteboard(name: name)
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}

/// Whether Lifeboat opens web links, and asking macOS to make it so, through the drivers
/// package's catalog (which goes through NSWorkspace). macOS shows its own confirmation.
public struct CatalogDefaultBrowser: DefaultBrowserProvider {
    private let catalog: BrowserDrivers.BrowserCatalog
    private let bundleIdentifier: String
    private let applicationURL: URL

    public init(catalog: BrowserDrivers.BrowserCatalog, bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "",
                applicationURL: URL = Bundle.main.bundleURL) {
        self.catalog = catalog
        self.bundleIdentifier = bundleIdentifier
        self.applicationURL = applicationURL
    }

    public func status() async -> DefaultBrowserStatus {
        guard !bundleIdentifier.isEmpty, let current = catalog.defaultBrowser() else { return .unknown }
        if current.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame { return .isDefault }
        let name = current.browser.flatMap { id in catalog.entries.first { $0.id == id }?.displayName }
        return .notDefault(currentName: name)
    }

    public func makeDefault() async throws {
        try await catalog.makeDefaultBrowser(applicationAt: applicationURL)
    }
}

/// Everything the app's windows stand on. The composition root makes one; `AppController` runs it.
@MainActor
public struct AppServices {
    public var model: LifeboatModel
    public var follower: any WindowFollower
    public var hotKeys: any HotKeyRegistering
    public var screens: ScreenGeometry
    /// The process of a browser, for docking beside its window.
    public var processIdentifier: @MainActor (BrowserID) -> Int32?
    /// The pretend world, in demo mode.
    public var demo: DemoWorld?
    /// Starting at login, file choosers, Accessibility, the Cmd+T tap, the pairing manifests and
    /// the update check. Nil gives a pretend set that changes nothing on the Mac.
    public var system: SystemServices?

    public init(model: LifeboatModel, follower: any WindowFollower, hotKeys: any HotKeyRegistering,
                screens: ScreenGeometry = .system,
                processIdentifier: @escaping @MainActor (BrowserID) -> Int32? = SidebarPanelController.runningProcess,
                demo: DemoWorld? = nil, system: SystemServices? = nil) {
        self.model = model
        self.follower = follower
        self.hotKeys = hotKeys
        self.screens = screens
        self.processIdentifier = processIdentifier
        self.demo = demo
        self.system = system
    }
}

/// The one place that decides what is real. Everything else is handed its dependencies.
@MainActor
public enum CompositionRoot {
    /// The real app: every browser driver the catalog knows, the data folder in
    /// `~/Library/Application Support/Lifeboat/` with the SQLite archive beside it, the system
    /// clipboard, NSWorkspace for System Settings and the default browser, the Accessibility
    /// window follower, and Carbon hot keys. Starts no browser and asks for nothing.
    public static func live(directory: URL? = nil) throws -> AppServices {
        let catalog = BrowserDrivers.BrowserCatalog()
        let environment = LifeboatEnvironment(
            openSystemURL: { NSWorkspace.shared.open($0) },
            pasteboard: AppKitPasteboard(),
            defaultBrowser: CatalogDefaultBrowser(catalog: catalog),
            revealFile: { NSWorkspace.shared.activateFileViewerSelecting([$0]) })
        // With no archive given, the model opens the SQLite archive in the data folder.
        let model = try LifeboatModel(directory: directory, drivers: catalog.allDrivers(), environment: environment)
        return AppServices(model: model, follower: AXWindowFollower(), hotKeys: CarbonHotKeyCenter(),
                           system: .live(model: model))
    }

    /// Demo mode: the same app on `DemoWorld`. The hot keys are real (they need no permission),
    /// so the command bar opens over any app exactly as it does for a real user.
    public static func demo(_ options: DemoWorld.Options = .demo, hotKeys: (any HotKeyRegistering)? = nil,
                            screens: ScreenGeometry = .system) async throws -> AppServices {
        let world = try await DemoWorld.make(options)
        return AppServices(model: world.model, follower: world.follower, hotKeys: hotKeys ?? CarbonHotKeyCenter(),
                           screens: screens, processIdentifier: { browser in DemoWorld.processIdentifier(of: browser) },
                           demo: world, system: world.pretendSystem(files: SystemFileChooser()))
    }
}
