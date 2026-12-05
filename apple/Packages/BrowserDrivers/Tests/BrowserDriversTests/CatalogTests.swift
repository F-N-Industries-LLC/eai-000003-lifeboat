import Foundation
import Testing
@testable import BrowserDrivers

final class FakeDefaultBrowser: DefaultBrowserService, @unchecked Sendable {
    private let state = Locked<(current: String?, userAccepts: Bool, requests: [URL])>((nil, true, []))

    init(current: String? = nil, userAccepts: Bool = true) {
        state.withLock {
            $0.current = current
            $0.userAccepts = userAccepts
        }
    }

    var requests: [URL] { state.withLock { $0.requests } }

    func defaultBrowserBundleIdentifier() -> String? { state.withLock { $0.current } }

    func setDefaultBrowser(applicationAt applicationURL: URL) async throws {
        let accepted = state.withLock { state -> Bool in
            state.requests.append(applicationURL)
            if state.userAccepts { state.current = "app.lifeboat.Lifeboat" }
            return state.userAccepts
        }
        if !accepted { throw DriverError.failed("The user kept the current default browser.") }
    }
}

@Suite("The catalogue of supported browsers")
struct BrowserCatalogEntryTests {
    @Test func theTable() {
        let rows = BrowserCatalogEntry.all.map {
            "\($0.id.rawValue)|\($0.displayName)|\($0.family.rawValue)|\($0.bundleIdentifier)|\($0.applicationSupportPath ?? "-")|\($0.downloadURL?.absoluteString ?? "-")"
        }
        #expect(rows == [
            "chrome|Google Chrome|chromium|com.google.Chrome|Google/Chrome|https://www.google.com/chrome/",
            "chrome-beta|Google Chrome Beta|chromium|com.google.Chrome.beta|Google/Chrome Beta|https://www.google.com/chrome/beta/",
            "chrome-dev|Google Chrome Dev|chromium|com.google.Chrome.dev|Google/Chrome Dev|https://www.google.com/chrome/dev/",
            "chrome-canary|Google Chrome Canary|chromium|com.google.Chrome.canary|Google/Chrome Canary|https://www.google.com/chrome/canary/",
            "chromium|Chromium|chromium|org.chromium.Chromium|Chromium|https://www.chromium.org/getting-involved/download-chromium/",
            "brave|Brave|chromium|com.brave.Browser|BraveSoftware/Brave-Browser|https://brave.com/download/",
            "edge|Microsoft Edge|chromium|com.microsoft.edgemac|Microsoft Edge|https://www.microsoft.com/edge/download",
            "vivaldi|Vivaldi|chromium|com.vivaldi.Vivaldi|Vivaldi|https://vivaldi.com/download/",
            "opera|Opera|chromium|com.operasoftware.Opera|com.operasoftware.Opera|https://www.opera.com/download",
            "safari|Safari|safari|com.apple.Safari|-|-",
            "safari-technology-preview|Safari Technology Preview|safari|com.apple.SafariTechnologyPreview|-|https://developer.apple.com/safari/technology-preview/",
        ])
    }

    @Test func idsAndBundleIdentifiersAreUnique() {
        let entries = BrowserCatalogEntry.all
        #expect(Set(entries.map(\.id)).count == entries.count)
        #expect(Set(entries.map { $0.bundleIdentifier.lowercased() }).count == entries.count)
    }

    @Test func capabilitiesSayWhatEachBrowserCanReallyDo() {
        for entry in BrowserCatalogEntry.all {
            // Events come from polling and no dictionary can move a tab: never claimed.
            #expect(!entry.capabilities.liveEvents && !entry.capabilities.moveTabs, "\(entry.id)")
            switch entry.id {
            case .safari, .safariTechnologyPreview, .opera:
                #expect(!entry.capabilities.profiles && !entry.capabilities.chromelessMiniWindow, "\(entry.id)")
            default:
                #expect(entry.capabilities.profiles && entry.capabilities.chromelessMiniWindow, "\(entry.id)")
            }
            #expect(entry.descriptor == BrowserDescriptor(
                id: entry.id, displayName: entry.displayName, family: entry.family, bundleIdentifier: entry.bundleIdentifier,
                downloadURL: entry.downloadURL, capabilities: entry.capabilities))
        }
    }

    @Test func lookups() {
        #expect(BrowserCatalogEntry.entry(for: .edge)?.bundleIdentifier == "com.microsoft.edgemac")
        #expect(BrowserCatalogEntry.entry(for: "netscape") == nil)
        #expect(BrowserCatalogEntry.entry(forBundleIdentifier: "COM.GOOGLE.CHROME")?.id == .chrome)
        #expect(BrowserCatalogEntry.entry(forBundleIdentifier: "com.apple.Safari")?.id == .safari)
        #expect(BrowserCatalogEntry.entry(forBundleIdentifier: "org.mozilla.firefox") == nil)
    }

    @Test func theStandardTimingIsTheOneTheBuildDocumentAsksFor() {
        let timing = DriverTiming.standard
        #expect(timing.frontmostPollInterval == 1)
        #expect(timing.backgroundPollInterval == 5)
        #expect(timing.scriptTimeout == 5)
        #expect(timing.settlePeriod <= 10 && timing.pendingOpenLifetime == 30)
    }
}

@Suite("Installed browsers, drivers and the default browser")
struct BrowserCatalogTests {
    @Test func listsWhatIsInstalledInCatalogueOrder() {
        let bench = Bench()
        for bundle in ["com.apple.Safari", "com.brave.Browser", "com.google.Chrome"] { bench.workspace.install(bundle) }
        let catalog = BrowserCatalog(environment: bench.environment(), defaultBrowser: FakeDefaultBrowser())
        #expect(catalog.installedBrowsers().map(\.id) == [.chrome, .brave, .safari])
        #expect(catalog.descriptors.count == 11)
        #expect(catalog.isInstalled(.brave))
        #expect(!catalog.isInstalled(.edge))
        #expect(!catalog.isInstalled("netscape"))
        #expect(catalog.installedDrivers().map(\.descriptor.id) == [.chrome, .brave, .safari])
        #expect(catalog.allDrivers().map(\.descriptor.id) == BrowserCatalogEntry.all.map(\.id))
        // Looking for browsers starts none, asks nothing and sends nothing.
        #expect(bench.workspace.launches.isEmpty && bench.runner.scripts.isEmpty)
        #expect(bench.automation.silentReadCount == 0 && bench.automation.promptCount == 0)
    }

    @Test func handsOutOneDriverPerBrowserOfTheRightKind() throws {
        let bench = Bench()
        let catalog = BrowserCatalog(environment: bench.environment(), defaultBrowser: FakeDefaultBrowser())
        for entry in BrowserCatalogEntry.all {
            let driver = try #require(catalog.driver(for: entry.id))
            #expect(driver.descriptor == entry.descriptor)
            switch entry.family {
            case .chromium: #expect(driver is ChromiumDriver)
            case .safari: #expect(driver is SafariDriver)
            }
            // The same object every time, so its events and what it remembers are shared.
            #expect(catalog.driver(for: entry.id) as AnyObject === driver as AnyObject)
        }
        #expect(catalog.driver(for: "netscape") == nil)
    }

    @Test func aCatalogueCanBeCutDown() {
        let bench = Bench()
        bench.workspace.install("com.google.Chrome")
        bench.workspace.install("com.apple.Safari")
        let onlySafari = BrowserCatalog(entries: [Bench.safariEntry], environment: bench.environment(), defaultBrowser: FakeDefaultBrowser())
        #expect(onlySafari.installedBrowsers().map(\.id) == [.safari])
        #expect(onlySafari.driver(for: .chrome) == nil)
        #expect(!onlySafari.isInstalled(.chrome))
    }

    @Test func reportsTheDefaultBrowser() {
        let bench = Bench()
        func catalog(_ current: String?) -> BrowserCatalog {
            BrowserCatalog(environment: bench.environment(), defaultBrowser: FakeDefaultBrowser(current: current))
        }
        #expect(catalog("com.google.Chrome").defaultBrowser() == DefaultBrowser(bundleIdentifier: "com.google.Chrome", browser: .chrome))
        #expect(catalog("com.apple.safari").defaultBrowser()?.browser == .safari)
        // A browser Lifeboat does not drive is still named.
        #expect(catalog("org.mozilla.firefox").defaultBrowser() == DefaultBrowser(bundleIdentifier: "org.mozilla.firefox", browser: nil))
        #expect(catalog(nil).defaultBrowser() == nil)
        #expect(catalog("app.lifeboat.Lifeboat").isDefaultBrowser(bundleIdentifier: "app.lifeboat.lifeboat"))
        #expect(!catalog("com.apple.Safari").isDefaultBrowser(bundleIdentifier: "app.lifeboat.Lifeboat"))
        #expect(!catalog(nil).isDefaultBrowser(bundleIdentifier: "app.lifeboat.Lifeboat"))
    }

    // F1 requirement 7: optional access (default browser) is requested only when the user turns the feature on.
    @Test func makingLifeboatTheDefaultIsOneExplicitRequest() async throws {
        let bench = Bench()
        let service = FakeDefaultBrowser(current: "com.apple.Safari")
        let catalog = BrowserCatalog(environment: bench.environment(), defaultBrowser: service)
        let lifeboat = URL(fileURLWithPath: "/Applications/Lifeboat.app")
        // Reading and listing never ask.
        _ = catalog.defaultBrowser()
        _ = catalog.installedBrowsers()
        _ = catalog.allDrivers()
        #expect(service.requests.isEmpty)

        try await catalog.makeDefaultBrowser(applicationAt: lifeboat)
        #expect(service.requests == [lifeboat])
        #expect(catalog.isDefaultBrowser(bundleIdentifier: "app.lifeboat.Lifeboat"))
        #expect(catalog.defaultBrowser() == DefaultBrowser(bundleIdentifier: "app.lifeboat.Lifeboat", browser: nil))
    }

    @Test func aUserWhoKeepsTheirBrowserIsAnErrorNotAChange() async {
        let bench = Bench()
        let service = FakeDefaultBrowser(current: "com.apple.Safari", userAccepts: false)
        let catalog = BrowserCatalog(environment: bench.environment(), defaultBrowser: service)
        await #expect(throws: DriverError.self) {
            try await catalog.makeDefaultBrowser(applicationAt: URL(fileURLWithPath: "/Applications/Lifeboat.app"))
        }
        #expect(catalog.defaultBrowser()?.browser == .safari)
    }

    @Test func theSettingsPanesTheUserIsSentTo() {
        #expect(SystemSettingsPane.automation.url.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        #expect(SystemSettingsPane.accessibility.url.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        #expect(SystemSettingsPane.defaultBrowser.url.absoluteString == "x-apple.systempreferences:com.apple.Desktop-Settings.extension")
        #expect(SystemSettingsPane.allCases.allSatisfy { $0.url.scheme == "x-apple.systempreferences" })
    }
}

/// The real system services, as far as they can be used without showing a prompt, starting a
/// browser or sending anything to one.
@Suite("System services", .timeLimit(.minutes(1)))
struct SystemServiceTests {
    @Test func theWorkspaceFindsSafariAndNoBrowserThatDoesNotExist() {
        let workspace = SystemBrowserWorkspace()
        let safari = workspace.applicationURL(forBundleIdentifier: "com.apple.Safari")
        #expect(safari?.pathExtension == "app")
        if let safari { #expect(workspace.executableURL(forApplicationAt: safari)?.lastPathComponent == "Safari") }
        #expect(workspace.applicationURL(forBundleIdentifier: "app.lifeboat.no-such-browser") == nil)
        #expect(workspace.runningProcess(forBundleIdentifier: "app.lifeboat.no-such-browser") == nil)
        #expect(workspace.executableURL(forApplicationAt: URL(fileURLWithPath: "/nonexistent/Nothing.app")) == nil)
        if let display = workspace.mainDisplayFrame() { #expect(display.width > 0 && display.height > 0) }
    }

    @Test func theCatalogueOnThisMacListsOnlyBrowsersThatAreThere() {
        let catalog = BrowserCatalog(environment: DriverEnvironment(), defaultBrowser: FakeDefaultBrowser())
        let installed = catalog.installedBrowsers()
        #expect(installed.contains { $0.id == .safari })
        for descriptor in installed {
            #expect(SystemBrowserWorkspace().applicationURL(forBundleIdentifier: descriptor.bundleIdentifier) != nil)
        }
    }

    @Test func runningAProgramDoesNotWaitForItAndReportsAMissingOne() throws {
        let workspace = SystemBrowserWorkspace()
        let started = Date()
        try workspace.runExecutable(at: URL(fileURLWithPath: "/bin/sleep"), arguments: ["1"])
        #expect(Date().timeIntervalSince(started) < 0.5)
        #expect(throws: DriverError.self) {
            try workspace.runExecutable(at: URL(fileURLWithPath: "/nonexistent/browser"), arguments: ["https://example.com/"])
        }
    }

    @Test func watchingForProcessEventsCostsNothingAndStopsCleanly() async {
        let stream = SystemBrowserWorkspace().processEvents(forBundleIdentifier: "app.lifeboat.no-such-browser")
        let task = Task { () -> Int in
            var count = 0
            for await _ in stream { count += 1 }
            return count
        }
        await settle()
        task.cancel()
        #expect(await task.value == 0)
    }

    @Test func consentForATargetThatIsNotRunningIsReadWithoutAPromptOrAWait() async {
        let permission = SystemAutomationPermission(statusTimeout: 2)
        let started = Date()
        let consent = await permission.consent(forBundleIdentifier: "app.lifeboat.no-such-browser", askUserIfNeeded: false)
        #expect(Date().timeIntervalSince(started) < 3)
        // Nothing with that identifier runs, so the system has no consent to report.
        #expect(consent == .targetNotRunning)
        #expect(consent.accessStatus == .browserNotRunning)
    }

    @Test func theDefaultBrowserCanBeReadWithoutAskingAnything() {
        // Whatever it is on this Mac; reading it must simply not fail or prompt.
        let identifier = SystemDefaultBrowserService().defaultBrowserBundleIdentifier()
        if let identifier { #expect(!identifier.isEmpty) }
    }

    @Test func aWaitWithADeadlineReturnsTheAnswerOrGivesUp() async {
        #expect(await withDeadline(seconds: 2) { 7 } == 7)
        let started = Date()
        let late: Int? = await withDeadline(seconds: 0.1) {
            Thread.sleep(forTimeInterval: 0.6)
            return 7
        }
        #expect(late == nil)
        #expect(Date().timeIntervalSince(started) < 0.5)
    }

    @Test func theGateLetsOneCallerThroughAtATimeInOrder() async {
        let gate = AsyncGate()
        let order = Locked<[Int]>([])
        let inside = Locked(0)
        let most = Locked(0)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    await gate.run {
                        let now = inside.withLock { value -> Int in
                            value += 1
                            return value
                        }
                        most.withLock { $0 = max($0, now) }
                        await Task.yield()
                        order.withLock { $0.append(i) }
                        inside.withLock { $0 -= 1 }
                    }
                }
            }
        }
        #expect(most.current == 1)
        #expect(order.current.sorted() == Array(0..<20))
    }
}
