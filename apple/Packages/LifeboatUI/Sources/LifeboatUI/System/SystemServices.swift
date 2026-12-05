import AppKit
import LifeboatCore
import ServiceManagement
import UniformTypeIdentifiers

// The parts of macOS that setup, settings and the import windows reach: starting at login, the
// open and save panels, opening a web page in the user's browser, and where the app's own files
// are. Each is behind a small protocol so the views and their tests never touch the real system,
// and demo mode never changes anything about the Mac it runs on.

// MARK: - Starting at login

/// Whether Lifeboat opens when the user logs in.
public enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case disabled
    /// Registered, but the user has to allow it under Login Items in System Settings.
    case needsApproval
    /// The system cannot do it for this copy of the app (for example a copy not in Applications).
    case unavailable(String)
}

@MainActor
public protocol LoginItemControlling: AnyObject {
    var status: LoginItemStatus { get }
    /// Turns starting at login on or off. Throws with a sentence a person can read.
    func setEnabled(_ enabled: Bool) throws
}

/// Starting at login through `SMAppService.mainApp` (macOS 13 and later). Registering needs no
/// permission prompt; macOS lists the app under Login Items, where the user can turn it off.
@MainActor
public final class SystemLoginItem: LoginItemControlling {
    public init() {}

    public var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .needsApproval
        case .notRegistered: return .disabled
        case .notFound: return .unavailable("This copy of Lifeboat cannot be opened at login. Move it to Applications first.")
        @unknown default: return .disabled
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            throw LoginItemError(message: enabled
                ? "macOS did not let Lifeboat open at login: \(error.localizedDescription)"
                : "macOS did not let Lifeboat stop opening at login: \(error.localizedDescription)")
        }
    }
}

public struct LoginItemError: Error, Equatable, LocalizedError {
    public var message: String
    public var errorDescription: String? { message }
}

/// A login item that only remembers, for demo mode and the tests.
@MainActor
public final class FakeLoginItem: LoginItemControlling {
    public var status: LoginItemStatus
    public var refuses: Bool
    public private(set) var changes: [Bool] = []

    public init(status: LoginItemStatus = .disabled, refuses: Bool = false) {
        self.status = status
        self.refuses = refuses
    }

    public func setEnabled(_ enabled: Bool) throws {
        changes.append(enabled)
        if refuses { throw LoginItemError(message: "macOS did not let Lifeboat open at login.") }
        status = enabled ? .enabled : .disabled
    }
}

// MARK: - Choosing files

/// What a file chooser is asked to choose.
public struct FileRequest: Equatable, Sendable {
    public var title: String
    public var message: String
    /// File name extensions that may be chosen ("json", "html"). Empty allows any file.
    public var extensions: [String]
    /// Where the chooser starts, when it matters.
    public var directory: URL?

    public init(title: String, message: String = "", extensions: [String] = [], directory: URL? = nil) {
        self.title = title
        self.message = message
        self.extensions = extensions
        self.directory = directory
    }
}

@MainActor
public protocol FileChoosing: AnyObject {
    /// A file to read. Nil when the user cancelled.
    func chooseFile(_ request: FileRequest) async -> URL?
    /// Where to write a new file. Nil when the user cancelled.
    func chooseSaveLocation(_ request: FileRequest, suggestedName: String) async -> URL?
}

/// The open and save panels. Reading a file the user chose needs no permission: Lifeboat is not
/// sandboxed, and the panel is the user's own choice.
@MainActor
public final class SystemFileChooser: FileChoosing {
    public init() {}

    public func chooseFile(_ request: FileRequest) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = request.title
        panel.message = request.message
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if !request.extensions.isEmpty {
            panel.allowedContentTypes = request.extensions.compactMap { UTType(filenameExtension: $0) }
        }
        if let directory = request.directory { panel.directoryURL = directory }
        NSApp.activate(ignoringOtherApps: true)
        return await panel.begin() == .OK ? panel.url : nil
    }

    public func chooseSaveLocation(_ request: FileRequest, suggestedName: String) async -> URL? {
        let panel = NSSavePanel()
        panel.title = request.title
        panel.message = request.message
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        if let directory = request.directory { panel.directoryURL = directory }
        NSApp.activate(ignoringOtherApps: true)
        return await panel.begin() == .OK ? panel.url : nil
    }
}

/// A chooser that answers with what it was given, for demo mode and the tests.
@MainActor
public final class FakeFileChooser: FileChoosing {
    /// The answers to give, first in first out. An empty queue answers nil (cancelled).
    public var files: [URL?] = []
    public var saveLocations: [URL?] = []
    public private(set) var requests: [FileRequest] = []

    public init(files: [URL?] = [], saveLocations: [URL?] = []) {
        self.files = files
        self.saveLocations = saveLocations
    }

    public func chooseFile(_ request: FileRequest) async -> URL? {
        requests.append(request)
        return files.isEmpty ? nil : files.removeFirst()
    }

    public func chooseSaveLocation(_ request: FileRequest, suggestedName: String) async -> URL? {
        requests.append(request)
        return saveLocations.isEmpty ? nil : saveLocations.removeFirst()
    }
}

// MARK: - Everything together

/// The system around the windows. The composition root makes one; demo mode and the tests make
/// one that changes nothing on the Mac.
@MainActor
public struct SystemServices {
    public var loginItem: any LoginItemControlling
    public var files: any FileChoosing
    /// Opens a web page (a download page, a release page) in the user's default browser.
    public var openWebPage: @MainActor (URL) -> Void
    /// Shows a file in the Finder.
    public var revealInFinder: @MainActor (URL) -> Void
    /// Asks whether this process may observe and filter keyboard events (Accessibility), and shows
    /// macOS's own request when `prompt` is true.
    public var accessibility: any AccessibilityTrust
    /// Whether the Cmd+T takeover can be installed. The real one is a CGEventTap.
    public var keyTaps: any KeyTapProviding
    /// Writes and removes the native messaging host manifests.
    public var nativeHost: NativeHostInstaller
    /// The update check, or nil where there is none (demo mode, the tests).
    public var updates: UpdateChecker?
    /// The app's version, as the About pane and the update check read it.
    public var appVersion: String

    public init(loginItem: any LoginItemControlling, files: any FileChoosing,
                openWebPage: @escaping @MainActor (URL) -> Void, revealInFinder: @escaping @MainActor (URL) -> Void,
                accessibility: any AccessibilityTrust, keyTaps: any KeyTapProviding, nativeHost: NativeHostInstaller,
                updates: UpdateChecker?, appVersion: String) {
        self.loginItem = loginItem
        self.files = files
        self.openWebPage = openWebPage
        self.revealInFinder = revealInFinder
        self.accessibility = accessibility
        self.keyTaps = keyTaps
        self.nativeHost = nativeHost
        self.updates = updates
        self.appVersion = appVersion
    }

    /// The real Mac: SMAppService, the open and save panels, NSWorkspace, the Accessibility
    /// trust check, a CGEventTap for Cmd+T, the manifests beside the bundled `lifeboat-host`, and
    /// the update check against the feed named in Info.plist.
    public static func live(model: LifeboatModel, bundle: Bundle = .main) -> SystemServices {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        return SystemServices(
            loginItem: SystemLoginItem(), files: SystemFileChooser(),
            openWebPage: { NSWorkspace.shared.open($0) },
            revealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
            accessibility: SystemAccessibilityTrust(), keyTaps: SystemKeyTaps(),
            nativeHost: NativeHostInstaller(hostPath: NativeHostInstaller.bundledHostPath(in: bundle), store: model.store),
            updates: UpdateChecker(configuration: .init(bundle: bundle), store: model.store, transport: URLSessionUpdateTransport()),
            appVersion: version)
    }

    /// Nothing on the Mac changes: pages and Finder reveals are only written down, the login item
    /// and the file choosers are fakes, the manifests go to a folder inside `home`, and there is no
    /// update check.
    public static func pretend(home: URL, store: DocumentStore, log: OpenedURLLog,
                               files: any FileChoosing = FakeFileChooser(),
                               loginItem: FakeLoginItem = FakeLoginItem(),
                               accessibility: FakeAccessibilityTrust = FakeAccessibilityTrust(),
                               keyTaps: FakeKeyTaps = FakeKeyTaps()) -> SystemServices {
        SystemServices(
            loginItem: loginItem, files: files,
            openWebPage: { log.append($0) }, revealInFinder: { log.append($0) },
            accessibility: accessibility, keyTaps: keyTaps,
            nativeHost: NativeHostInstaller(hostPath: home.appendingPathComponent("Lifeboat.app/Contents/MacOS/lifeboat-host").path,
                                            store: store, home: home),
            updates: nil, appVersion: "1.0.0")
    }
}
