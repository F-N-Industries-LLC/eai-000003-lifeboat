import AppKit
import LifeboatCore

/// The app's delegate. It reads how the app was started, builds the real app or the demo through
/// the composition root, and hands everything else to `AppController`.
@MainActor
public final class LifeboatAppDelegate: NSObject, NSApplicationDelegate {
    public let options: LaunchOptions
    public private(set) var controller: AppController?
    /// Receives links from the first moment of the launch; they wait for the model.
    public let links = LinkReceiver()
    /// Called once the controller is running. The engineers who add setup, settings and import
    /// register their windows with `controller.panels` here.
    public var onReady: (@MainActor (AppController) -> Void)?

    private var isTerminating = false

    public init(options: LaunchOptions = .current) {
        self.options = options
    }

    /// True inside a test run that uses the app as its host: the app then starts nothing, so the
    /// tests never touch the user's data, browsers or hot keys.
    public static var isHostingTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        guard !Self.isHostingTests, options.snapshotDirectory == nil else { return }
        // The link that started the app arrives during launch, so the handler goes in first.
        // The demo never takes the user's links: it is not their browser.
        if !options.isDemo { links.install() }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isHostingTests else { return }
        if let problem = options.problem {
            FileHandle.standardError.write(Data("Lifeboat: \(problem)\n".utf8))
            exit(64)
        }
        if let directory = options.snapshotDirectory {
            Task { await self.runSnapshots(into: directory) }
            return
        }
        Task { await self.launch() }
    }

    private func launch() async {
        do {
            let services: AppServices
            if options.isDemo {
                services = try await CompositionRoot.demo()
            } else {
                services = try CompositionRoot.live(directory: options.dataDirectory)
                await services.model.start()
            }
            var controllerOptions = AppController.Options()
            // A data folder of its own leaves everything outside it alone.
            if options.dataDirectory != nil { controllerOptions.changesSystem = false }
            let controller = AppController(services: services, options: controllerOptions, links: links)
            controller.menus.onQuit = { NSApp.terminate(nil) }
            self.controller = controller
            controller.start()
            // Shortcuts actions act on the user's own data only, never on the demo's.
            if !options.isDemo { LifeboatShortcutsActions.attach(services.model) }
            onReady?(controller)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Lifeboat could not start."
            alert.informativeText = (error as? LifeboatError)?.message ?? error.localizedDescription
            alert.addButton(withTitle: "Quit")
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    private func runSnapshots(into directory: URL) async {
        do {
            let filter = options.sceneFilter
            let scenes = filter.isEmpty ? SnapshotScenes.all
                : SnapshotScenes.all.filter { scene in filter.contains { scene.name.hasPrefix($0) } }
            let written = try await SnapshotRunner.run(into: directory, scenes: scenes)
            print("Lifeboat: wrote \(written.count) pictures to \(directory.path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Lifeboat: the snapshot run failed: \(error)\n".utf8))
            exit(1)
        }
    }

    /// Lifeboat lives in its panels and the menu bar; closing a window never quits it.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon brings the sidebar back.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        controller?.model.setSidebarVisible(true)
        return false
    }

    /// Files and addresses macOS hands over without a "get URL" event. A Lifeboat backup file
    /// opened from the Finder goes to the backup import window, never to a browser.
    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if Self.isBackupFile(url), let controller {
                controller.imports.openBackup(url)
            } else {
                links.receive(url)
            }
        }
    }

    /// A Lifeboat backup file, by its name.
    public nonisolated static func isBackupFile(_ url: URL) -> Bool {
        url.isFileURL && url.lastPathComponent.lowercased().hasSuffix(".lifeboat.json")
    }

    /// Quitting waits for the data to be written.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller, !isTerminating else { return .terminateNow }
        isTerminating = true
        LifeboatShortcutsActions.attach(nil)
        Task {
            await controller.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

/// The app's entry point. The app target's `main.swift` is one line: `LifeboatApplication.main()`.
@MainActor
public enum LifeboatApplication {
    private static var delegate: LifeboatAppDelegate?
    private static var signalSources: [any DispatchSourceSignal] = []

    /// `kill` and Ctrl-C quit the app the way the Quit command does, so what is unsaved is
    /// written and the demo's temporary folder is removed.
    private static func quitOnSignals() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            // The handler runs as a block on the main queue. Quitting waits for the data to be
            // written by work that is itself queued on the main queue, so the quit is started from
            // the run loop instead, where that work can still run while it waits.
            source.setEventHandler {
                MainActor.assumeIsolated {
                    NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    public static func main(options: LaunchOptions = .current,
                            onReady: (@MainActor (AppController) -> Void)? = nil) -> Never {
        // Arguments that make no sense are refused before anything is shown.
        if let problem = options.problem, !LifeboatAppDelegate.isHostingTests {
            FileHandle.standardError.write(Data("Lifeboat: \(problem)\n".utf8))
            exit(64)
        }
        let app = NSApplication.shared
        let delegate = LifeboatAppDelegate(options: options)
        delegate.onReady = onReady
        Self.delegate = delegate
        app.delegate = delegate
        // A snapshot run shows nothing in the Dock and takes nothing from the user.
        app.setActivationPolicy(options.snapshotDirectory != nil ? .accessory : .regular)
        if !LifeboatAppDelegate.isHostingTests { quitOnSignals() }
        app.run()
        exit(0)
    }
}
