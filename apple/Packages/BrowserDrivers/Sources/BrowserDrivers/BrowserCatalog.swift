import AppKit
import Foundation

/// Reads and changes the system's default browser. Behind a protocol because changing it shows a
/// system consent prompt, which no test can answer.
public protocol DefaultBrowserService: Sendable {
    /// Bundle identifier of the application that opens `https` links now, or nil when there is none.
    func defaultBrowserBundleIdentifier() -> String?
    /// Asks the system to make the application at `applicationURL` the default browser. The system
    /// shows its own prompt; this returns once the user has answered, and throws when they kept
    /// their current browser.
    func setDefaultBrowser(applicationAt applicationURL: URL) async throws
}

/// `NSWorkspace.urlForApplication(toOpen:)` and `NSWorkspace.setDefaultApplication(at:toOpenURLsWithScheme:)`.
public struct SystemDefaultBrowserService: DefaultBrowserService {
    public init() {}

    public func defaultBrowserBundleIdentifier() -> String? {
        guard let probe = URL(string: "https://example.com/"),
              let applicationURL = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return nil }
        return Bundle(url: applicationURL)?.bundleIdentifier
    }

    public func setDefaultBrowser(applicationAt applicationURL: URL) async throws {
        // The system treats http and https as one choice and asks the user once, for http.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.setDefaultApplication(at: applicationURL, toOpenURLsWithScheme: "http") { error in
                if let error {
                    continuation.resume(throwing: DriverError.failed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

/// The default browser as the system reports it.
public struct DefaultBrowser: Equatable, Sendable {
    public var bundleIdentifier: String
    /// Set when the default browser is one Lifeboat supports.
    public var browser: BrowserID?

    public init(bundleIdentifier: String, browser: BrowserID?) {
        self.bundleIdentifier = bundleIdentifier
        self.browser = browser
    }
}

/// The supported browsers on this Mac: which are installed, a driver for each, and the default browser.
///
/// One catalogue should live for the life of the app: it hands out one driver per browser, and that
/// driver's event stream, remembered consent and remembered windows are shared by everyone who asks.
public final class BrowserCatalog: @unchecked Sendable {
    public let entries: [BrowserCatalogEntry]
    private let environment: DriverEnvironment
    private let defaultBrowserService: any DefaultBrowserService
    private let drivers = Locked<[BrowserID: any BrowserDriver]>([:])

    /// - Parameters:
    ///   - entries: the browsers to offer. Defaults to every supported browser.
    ///   - environment: the system, or test doubles; handed to every driver.
    ///   - defaultBrowser: the system's default-browser setting, or a test double.
    public init(entries: [BrowserCatalogEntry] = BrowserCatalogEntry.all, environment: DriverEnvironment = .system,
                defaultBrowser: any DefaultBrowserService = SystemDefaultBrowserService()) {
        self.entries = entries
        self.environment = environment
        self.defaultBrowserService = defaultBrowser
    }

    /// Every supported browser, installed or not, in catalogue order.
    public var descriptors: [BrowserDescriptor] { entries.map(\.descriptor) }

    public func isInstalled(_ browser: BrowserID) -> Bool {
        guard let entry = entries.first(where: { $0.id == browser }) else { return false }
        return environment.workspace.applicationURL(forBundleIdentifier: entry.bundleIdentifier) != nil
    }

    /// The supported browsers found on this Mac, in catalogue order.
    public func installedBrowsers() -> [BrowserDescriptor] {
        entries.filter { environment.workspace.applicationURL(forBundleIdentifier: $0.bundleIdentifier) != nil }
            .map(\.descriptor)
    }

    /// The driver for a supported browser, installed or not (a driver for a missing browser answers
    /// `.notInstalled`). Nil for an id that is not in the catalogue. Always the same object for the same id.
    public func driver(for browser: BrowserID) -> (any BrowserDriver)? {
        guard let entry = entries.first(where: { $0.id == browser }) else { return nil }
        return drivers.withLock { drivers in
            if let existing = drivers[browser] { return existing }
            let driver: any BrowserDriver
            switch entry.family {
            case .chromium: driver = ChromiumDriver(entry: entry, environment: environment)
            case .safari: driver = SafariDriver(entry: entry, environment: environment)
            }
            drivers[browser] = driver
            return driver
        }
    }

    /// A driver for every browser in the catalogue.
    public func allDrivers() -> [any BrowserDriver] {
        entries.compactMap { driver(for: $0.id) }
    }

    /// A driver for every supported browser found on this Mac.
    public func installedDrivers() -> [any BrowserDriver] {
        installedBrowsers().compactMap { driver(for: $0.id) }
    }

    // MARK: Default browser

    public func defaultBrowser() -> DefaultBrowser? {
        guard let bundleIdentifier = defaultBrowserService.defaultBrowserBundleIdentifier() else { return nil }
        let wanted = bundleIdentifier.lowercased()
        return DefaultBrowser(
            bundleIdentifier: bundleIdentifier,
            browser: entries.first { $0.bundleIdentifier.lowercased() == wanted }?.id)
    }

    /// True when the application with this bundle identifier (Lifeboat's own) opens web links.
    public func isDefaultBrowser(bundleIdentifier: String) -> Bool {
        defaultBrowserService.defaultBrowserBundleIdentifier()?.lowercased() == bundleIdentifier.lowercased()
    }

    /// "Make Lifeboat the default": asks the system to hand web links to the application at
    /// `applicationURL`. The system shows its own consent prompt. Throws when the user declines.
    public func makeDefaultBrowser(applicationAt applicationURL: URL) async throws {
        try await defaultBrowserService.setDefaultBrowser(applicationAt: applicationURL)
    }
}

/// The System Settings panes Lifeboat sends the user to when something has to be allowed by hand.
public enum SystemSettingsPane: String, Sendable, CaseIterable {
    /// Privacy & Security, Automation: where control of a browser is allowed after it was refused.
    case automation = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    /// Privacy & Security, Accessibility: needed for the docked sidebar and the Cmd+T takeover.
    case accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    /// Desktop & Dock, which holds the default web browser choice.
    case defaultBrowser = "x-apple.systempreferences:com.apple.Desktop-Settings.extension"

    public var url: URL {
        // The raw values above are fixed, well-formed addresses.
        URL(string: rawValue) ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")
    }
}
