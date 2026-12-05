import BrowserDrivers
import BrowserDriverKit
import Foundation
import LifeboatCore

/// A complete Lifeboat running on pretend browsers: the real model, the real storage and the real
/// archive, in a temporary folder, with a fake Chrome and a fake Safari in place of the real ones.
///
/// Demo mode, the snapshot harness and the UI tests all stand on this. It touches no real
/// browser, reads and writes nothing outside its own temporary folder, sends no Apple Event and
/// needs no permission. Everything in it is invented.
@MainActor
public final class DemoWorld {
    public let model: LifeboatModel
    public let chrome: FakeBrowserDriver
    public let safari: FakeBrowserDriver
    public let follower: FakeWindowFollower
    public let pasteboard: InMemoryPasteboard
    public let directory: URL
    public let clock: DemoClock
    /// System Settings addresses the model asked to open, in order. Nothing is really opened.
    public let openedSystemURLs = OpenedURLLog()
    /// Whether the pretend Arc is running, for the Arc import's quit-Arc question.
    public let arcRunning = DemoSwitch()

    /// The frame the pretend browser window has, in the drivers' coordinates (origin top left).
    public static let browserFrame = WindowFrame(x: 300, y: 90, width: 1120, height: 780)

    /// How the world is put together.
    public struct Options: Sendable {
        /// A clock that stands still, so that every run draws the same picture.
        public var fixedClock = false
        /// How often the model's own background check runs. Nil leaves it to the caller.
        public var housekeepingInterval: TimeInterval? = 60
        /// Finish setup and connect both browsers. False leaves the world as a first launch.
        public var completesSetup = true
        /// Fill it with the demo's Spaces, pins, tabs, archive and rules. False leaves it empty
        /// apart from the starter Space.
        public var populates = true
        public var chrome: FakeBrowserDriver?
        public var safari: FakeBrowserDriver?
        /// A Unix socket for extensions to pair over. Nil keeps pairing closed.
        public var pairingSocketPath: String?
        /// Keep the first-run guide in the sidebar. The pictures and the tests start with it put
        /// away, as a user who has done the steps would; the interactive demo shows it.
        public var showsGuide = true

        public init() {}

        public static let demo = Options()
        public static var snapshot: Options {
            var options = Options()
            options.fixedClock = true
            options.housekeepingInterval = nil
            options.showsGuide = false
            return options
        }
        /// For tests: both browsers connected, setup finished, nothing else.
        public static var bare: Options {
            var options = Options()
            options.fixedClock = true
            options.housekeepingInterval = nil
            options.populates = false
            options.showsGuide = false
            return options
        }
    }

    public static func make(_ options: Options = .demo) async throws -> DemoWorld {
        let world = try DemoWorld(options)
        await world.model.start()
        if options.completesSetup {
            try await world.model.connectBrowser(.chrome)
            try await world.model.connectBrowser(.safari)
            try world.model.finishSetup()
            await world.settle()
        }
        if options.populates && options.completesSetup {
            try await world.populate()
        }
        if !options.showsGuide { world.model.dismissGuide() }
        return world
    }

    private init(_ options: Options) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lifeboat-demo-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        chrome = options.chrome ?? .chrome()
        safari = options.safari ?? .safari()
        follower = FakeWindowFollower(initialFrame: DemoWorld.browserFrame)
        pasteboard = InMemoryPasteboard()
        clock = DemoClock(fixedAt: options.fixedClock ? DemoWorld.fixedDate : nil)
        let clock = self.clock
        let log = openedSystemURLs
        let arcRunning = self.arcRunning
        let environment = LifeboatEnvironment(
            arcSidebarURL: directory.appendingPathComponent("no-arc/StorableSidebar.json"),
            isArcRunning: { arcRunning.isOn },
            openSystemURL: { log.append($0) },
            pasteboard: pasteboard,
            defaultBrowser: FakeDefaultBrowser(.isDefault),
            pairingSocket: options.pairingSocketPath.map { .path($0) } ?? .disabled,
            housekeepingInterval: options.housekeepingInterval,
            revealFile: { log.append($0) })
        model = try LifeboatModel(directory: directory, drivers: [chrome, safari], environment: environment,
                                  clock: { clock.now })
    }

    /// Monday 7 December 2026, 10:24 in the morning, UTC.
    public static let fixedDate = Date(timeIntervalSince1970: 1_796_639_040)

    /// Stops the model and removes the temporary folder.
    public func tearDown() async {
        await model.shutDown()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Waits until Lifeboat has caught up with everything the pretend browsers have done.
    @discardableResult
    public func settle(timeout: TimeInterval = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isSettled {
                for _ in 0..<5 { await Task.yield() }
                if isSettled { return true }
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        return false
    }

    private var isSettled: Bool {
        let session = model.session
        guard session.isIdle else { return false }
        for driver in [chrome, safari] {
            guard let connection = session.connection(for: driver.descriptor.id), connection.isConnected,
                  connection.access == .granted, connection.isInstalled else { continue }
            if session.lastSnapshot(of: driver.descriptor.id) != driver.state { return false }
            if session.allTabs.contains(where: { $0.browser == driver.descriptor.id && !$0.isConfirmed }) { return false }
        }
        return true
    }

    /// The process number the pretend browsers answer to, for the window follower. No real
    /// process is ever looked at.
    public static func processIdentifier(of browser: BrowserID) -> Int32? {
        switch browser {
        case .chrome: return 70_001
        case .safari: return 70_002
        default: return nil
        }
    }

    public func driver(for browser: BrowserID) -> FakeBrowserDriver? {
        [chrome, safari].first { $0.descriptor.id == browser }
    }

    public func space(named name: String) -> Space? {
        model.spaces.first { $0.name == name }
    }

    /// Opens a page as an ordinary open tab of a Space and gives it a title, as if the user had
    /// browsed there.
    @discardableResult
    public func openTab(_ title: String, _ address: String, in space: SpaceID, activate: Bool = false) async throws -> TabRef? {
        guard let url = URL(string: address) else { return nil }
        let ref = try await model.session.open(url, in: space, activate: activate)
        if let ref { driver(for: ref.browser)?.simNavigate(ref, title: title) }
        return ref
    }
}

/// A clock that either follows the real one or stands still at a chosen moment and moves only
/// when told to.
public final class DemoClock: @unchecked Sendable {
    private let lock = NSLock()
    private var fixed: Date?

    public init(fixedAt date: Date? = nil) {
        fixed = date
    }

    public var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return fixed ?? Date()
    }

    /// Moves a standing clock forward. A running clock is left alone.
    public func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        if let current = fixed { fixed = current.addingTimeInterval(seconds) }
    }
}

/// A switch the demo and the tests flip, read from any thread.
public final class DemoSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init() {}

    public var isOn: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

public final class OpenedURLLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []

    public init() {}

    public func append(_ url: URL) {
        lock.lock()
        stored.append(url)
        lock.unlock()
    }

    public var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

// MARK: - The invented data

extension DemoWorld {
    private struct Page {
        var title: String
        var address: String
        init(_ title: String, _ address: String) {
            self.title = title
            self.address = address
        }
    }

    /// Fills the world: four Spaces with colours and icons, eight favorites, folders three deep,
    /// a few dozen open tabs across the two browsers, archive entries and routing rules.
    func populate() async throws {
        // Spaces. Setup made "Personal" already; it moves to second place.
        let work = try model.createSpace(name: "Work", color: "#3B82F6", icon: "symbol:briefcase",
                                         homeBrowser: .chrome, profile: "Profile 1")
        guard let starter = space(named: LifeboatModel.starterSpaceName) else { return }
        try model.setSpaceColor(starter.id, to: "#10B981")
        try model.setSpaceIcon(starter.id, to: "symbol:house")
        try model.setSpaceHomeBrowser(starter.id, to: .safari)
        try model.setSpaceArchivePeriod(starter.id, to: .hours24)
        guard let personal = space(named: starter.name) else { return }
        let side = try model.createSpace(name: "Side Project", color: "#8B5CF6", icon: "symbol:code", homeBrowser: .chrome)
        let reading = try model.createSpace(name: "Reading", color: "#F59E0B", icon: "symbol:book",
                                            homeBrowser: .safari, archivePeriod: .days7)
        try model.moveSpace(work.id, toIndex: 0)

        // Favorites, shared by every Space.
        let favorites = [
            Page("Mail", "https://mailbox.example/inbox"),
            Page("Calendar", "https://calendar.example/week"),
            Page("Linear", "https://linear.app/harbor/active"),
            Page("GitHub", "https://github.com/harbor-labs"),
            Page("Figma", "https://www.figma.com/files/recent"),
            Page("Notion", "https://www.notion.so/harbor/home"),
            Page("Slack", "https://app.slack.com/client/harbor"),
            Page("Spotify", "https://open.spotify.com/collection"),
        ]
        var favoriteIDs: [String: ItemID] = [:]
        for page in favorites {
            favoriteIDs[page.title] = try model.addFavorite(url: page.address, title: page.title).id
        }

        // Work: folders three deep.
        let planning = try model.createFolder(named: "Planning", space: work.id)
        try model.addPinnedItem(url: "https://www.notion.so/harbor/q3-roadmap", title: "Q3 roadmap", inSpace: work.id, folder: planning.id)
        let board = try model.addPinnedItem(url: "https://linear.app/harbor/cycle/42", title: "Sprint board", inSpace: work.id, folder: planning.id)
        let budget = try model.createFolder(named: "Budget", in: planning.id, space: work.id)
        try model.addPinnedItem(url: "https://docs.example/sheets/q3-budget", title: "Q3 budget", inSpace: work.id, folder: budget.id)
        try model.addPinnedItem(url: "https://docs.example/sheets/headcount", title: "Headcount plan", inSpace: work.id, folder: budget.id)
        let vendors = try model.createFolder(named: "Vendors", in: budget.id, space: work.id)
        try model.addPinnedItem(url: "https://docs.example/sheets/vendor-quotes", title: "Vendor quotes", inSpace: work.id, folder: vendors.id)
        try model.setFolderCollapsed(vendors.id, true)
        let design = try model.addPinnedItem(url: "https://www.figma.com/file/lifeboat-design-system", title: "Design system", inSpace: work.id)
        let pulls = try model.addPinnedItem(url: "https://github.com/harbor-labs/lifeboat/pulls", title: "Pull requests", inSpace: work.id)
        let onCall = try model.createFolder(named: "On call", space: work.id)
        try model.addPinnedItem(url: "https://status.example/", title: "Status page", inSpace: work.id, folder: onCall.id)
        try model.addPinnedItem(url: "https://wiki.example/runbook", title: "Runbook", inSpace: work.id, folder: onCall.id)
        try model.addPinnedItem(url: "https://alerts.example/open", title: "Open alerts", inSpace: work.id, folder: onCall.id)
        try model.setFolderCollapsed(onCall.id, true)
        try model.addPinnedItem(url: "https://wiki.example/team", title: "Team wiki", inSpace: work.id)

        // Personal.
        try model.addPinnedItem(url: "https://bank.example/accounts", title: "Bank", inSpace: personal.id)
        let recipes = try model.createFolder(named: "Recipes", space: personal.id)
        try model.addPinnedItem(url: "https://cooking.example/weeknight-ramen", title: "Weeknight ramen", inSpace: personal.id, folder: recipes.id)
        try model.addPinnedItem(url: "https://cooking.example/sourdough-schedule", title: "Sourdough schedule", inSpace: personal.id, folder: recipes.id)
        let trip = try model.createFolder(named: "Lisbon in March", space: personal.id)
        try model.addPinnedItem(url: "https://flights.example/lis", title: "Flights", inSpace: personal.id, folder: trip.id)
        try model.addPinnedItem(url: "https://stays.example/alfama-apartment", title: "Apartment in Alfama", inSpace: personal.id, folder: trip.id)
        try model.addPinnedItem(url: "https://photos.example/library", title: "Photos", inSpace: personal.id)

        // Side Project: a pinned pair of pages.
        try model.addPinnedItem(url: "https://github.com/tidewater/tide-charts", title: "tide-charts", inSpace: side.id)
        try model.addPinnedItem(url: "https://deploy.example/tide-charts", title: "Deploys", inSpace: side.id)
        try model.store.transact("Pin a split pair") { document in
            let last = document.items.filter { $0.spaceId == side.id && $0.parentId == nil }.map(\.order).max() ?? 0
            document.items.append(Item(spaceId: side.id, kind: .splitPair, title: "Docs", url: "https://docs.example/tide-api",
                                       secondUrl: "http://localhost:5173/", secondTitle: "Preview", order: last + 1))
        }

        // Reading.
        try model.addPinnedItem(url: "https://read.example/later", title: "Read later", inSpace: reading.id)
        try model.addPinnedItem(url: "https://news.example/front", title: "Front page", inSpace: reading.id)

        // Open tabs. Each Space's tabs live in its own browser window.
        let workTabs = [
            Page("Review: build only the visible rows · Pull Request #482", "https://github.com/harbor-labs/lifeboat/pull/482"),
            Page("Standup notes, Thursday", "https://www.notion.so/harbor/standup-thursday"),
            Page("Flaky test dashboard", "https://ci.example/harbor/flaky"),
            Page("Swift Testing | Documentation", "https://developer.apple.com/documentation/testing"),
            Page("Launch checklist", "https://www.notion.so/harbor/launch-checklist"),
            Page("Customer interview: Okafor Logistics", "https://docs.example/notes/okafor-logistics"),
            Page("Release notes draft", "https://docs.example/notes/release-1-0"),
            Page("Pricing page copy", "https://www.figma.com/file/pricing-page"),
            Page("Accessibility audit: sidebar", "https://docs.example/notes/a11y-sidebar"),
            Page("Team offsite: options", "https://docs.example/notes/offsite"),
            Page("LIFE-311 Docked sidebar drifts on a second display", "https://linear.app/harbor/issue/LIFE-311"),
        ]
        let personalTabs = [
            Page("Order confirmed: cast-iron pan", "https://shop.example/orders/88217"),
            Page("Dentist: reschedule appointment", "https://clinic.example/appointments"),
            Page("Saturday long run route", "https://maps.example/routes/long-run"),
            Page("Best pastel de nata in Lisbon", "https://food.example/lisbon-pastel-de-nata"),
            Page("Tram 28 timetable", "https://transit.example/lisbon/28"),
            Page("Renter's insurance renewal", "https://insure.example/renewal"),
            Page("How to season a cast-iron pan", "https://cooking.example/season-cast-iron"),
        ]
        let sideTabs = [
            Page("NOAA tide predictions API", "https://tides.example/api"),
            Page("Charting harmonic constituents", "https://blog.example/harmonic-constituents"),
            Page("Issue #31: wrong datum for Pacific stations", "https://github.com/tidewater/tide-charts/issues/31"),
            Page("SwiftUI Charts | Documentation", "https://developer.apple.com/documentation/charts"),
            Page("localhost:5173", "http://localhost:5173/stations/9414290"),
            Page("Domain renewal", "https://domains.example/tide-charts"),
        ]
        let readingTabs = [
            Page("The case for boring technology", "https://essays.example/boring-technology"),
            Page("How lighthouses were built at sea", "https://history.example/lighthouses"),
            Page("A field guide to knots", "https://outdoors.example/knots"),
            Page("Why the tide comes in twice a day", "https://science.example/two-tides"),
            Page("Small tools, sharp tools", "https://essays.example/small-tools"),
            Page("Reading list: winter", "https://read.example/lists/winter"),
            Page("The lifeboat crews of Cornwall", "https://history.example/cornwall-lifeboats"),
            Page("Typography for interfaces", "https://design.example/type-for-ui"),
        ]
        var firstWorkTab: TabRef?
        for (space, pages) in [(reading, readingTabs), (personal, personalTabs), (side, sideTabs), (work, workTabs)] {
            for page in pages {
                let ref = try await openTab(page.title, page.address, in: space.id)
                if space.id == work.id, firstWorkTab == nil { firstWorkTab = ref }
            }
        }
        await settle()
        // In Safari the user was last looking at a Personal page, so that window is in front there.
        if let personalWindow = model.session.window(for: personal),
           let tab = safari.state.windows.first(where: { $0.ref == personalWindow })?.tabs.first {
            safari.simActivateTab(tab.ref)
            await settle()
        }

        // The Space the demo opens on, with a few pinned items and favorites open.
        try await model.activateSpace(work.id)
        await settle()
        let opened: [(ItemID?, String)] = [
            (favoriteIDs["Mail"], "Inbox (3)"), (favoriteIDs["Linear"], "Active issues"),
            (favoriteIDs["GitHub"], "Harbor Labs"), (board.id, "Sprint board"), (pulls.id, "Pull requests"),
            (design.id, "Design system"),
        ]
        for (id, title) in opened {
            guard let id else { continue }
            try await model.activateItem(id)
            await settle()
            if let tab = model.session.tab(linkedTo: id) { chrome.simNavigate(tab.ref, title: title) }
        }
        await settle()
        // "Design system" has wandered to another site, so its return control shows.
        if let tab = model.session.tab(linkedTo: design.id) {
            chrome.simNavigate(tab.ref, title: "Icon set · Community", url: "https://community.example/icons")
        }
        await settle()
        if let firstWorkTab {
            try await model.activateTab(firstWorkTab)
            await settle()
        }

        try await populateArchive(work: work, personal: personal, side: side, reading: reading)

        // Routing rules.
        try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "zoom.us", destination: .space(work.id)))
        try model.addRule(RuleDraft(matchType: .contains, matchValue: "github.com/harbor-labs", destination: .space(work.id)))
        try model.addRule(RuleDraft(matchType: .contains, matchValue: "", sourceApp: "Slack",
                                    destination: .profile(browser: .chrome, directory: "Profile 1")))
        try model.addRule(RuleDraft(matchType: .hostEndsWith, matchValue: "essays.example", destination: .space(reading.id)))
        model.store.undoStack.removeAll()
        model.expireUndoOffers()
        await settle()
    }

    private func populateArchive(work: Space, personal: Space, side: Space, reading: Space) async throws {
        struct Closed {
            var title: String
            var address: String
            var space: Space
            var hoursAgo: Double
            var reason: ArchiveReason
        }
        let closed: [Closed] = [
            Closed(title: "Q3 budget: draft 2", address: "https://docs.example/sheets/q3-budget-draft-2", space: work, hoursAgo: 0.4, reason: .manual),
            Closed(title: "Okafor Logistics: contract redlines", address: "https://docs.example/notes/okafor-redlines", space: work, hoursAgo: 1.2, reason: .clear),
            Closed(title: "Pull Request #471: archive search", address: "https://github.com/harbor-labs/lifeboat/pull/471", space: work, hoursAgo: 1.2, reason: .clear),
            Closed(title: "Xcode Cloud build 1182", address: "https://ci.example/harbor/builds/1182", space: work, hoursAgo: 1.2, reason: .clear),
            Closed(title: "The lifeboat crews of Cornwall, part 2", address: "https://history.example/cornwall-lifeboats-2", space: reading, hoursAgo: 3, reason: .auto),
            Closed(title: "Tide tables for Monterey Bay", address: "https://tides.example/monterey", space: side, hoursAgo: 5, reason: .auto),
            Closed(title: "Cast-iron pan, 26 cm", address: "https://shop.example/pans/26", space: personal, hoursAgo: 7, reason: .manual),
            Closed(title: "Design review: empty states", address: "https://www.figma.com/file/empty-states", space: work, hoursAgo: 13, reason: .auto),
            Closed(title: "LIFE-298 Command bar loses focus", address: "https://linear.app/harbor/issue/LIFE-298", space: work, hoursAgo: 14, reason: .auto),
            Closed(title: "Sourdough troubleshooting", address: "https://cooking.example/sourdough-troubleshooting", space: personal, hoursAgo: 20, reason: .auto),
            Closed(title: "Harmonic analysis in 200 lines", address: "https://blog.example/harmonic-200-lines", space: side, hoursAgo: 26, reason: .auto),
            Closed(title: "What makes a good changelog", address: "https://essays.example/changelogs", space: reading, hoursAgo: 30, reason: .auto),
            Closed(title: "Lisbon: three-day itinerary", address: "https://travel.example/lisbon-three-days", space: personal, hoursAgo: 49, reason: .manual),
            Closed(title: "Quarterly planning: retro", address: "https://www.notion.so/harbor/planning-retro", space: work, hoursAgo: 52, reason: .auto),
            Closed(title: "Station 9414290 metadata", address: "https://tides.example/stations/9414290", space: side, hoursAgo: 75, reason: .auto),
            Closed(title: "On the design of everyday maps", address: "https://design.example/everyday-maps", space: reading, hoursAgo: 98, reason: .auto),
            Closed(title: "Offsite venue: boathouse", address: "https://venues.example/boathouse", space: work, hoursAgo: 120, reason: .manual),
            Closed(title: "Train to Sintra", address: "https://transit.example/sintra", space: personal, hoursAgo: 170, reason: .auto),
            Closed(title: "A short history of the foghorn", address: "https://history.example/foghorn", space: reading, hoursAgo: 220, reason: .auto),
            Closed(title: "Swift concurrency: actors in practice", address: "https://blog.example/actors-in-practice", space: side, hoursAgo: 290, reason: .auto),
        ]
        let now = clock.now
        var entries: [ArchiveEntry] = []
        for page in closed {
            entries.append(ArchiveEntry(title: page.title, url: page.address, spaceId: page.space.id, spaceName: page.space.name,
                                        browser: page.space.homeBrowser, closedAt: now.addingTimeInterval(-page.hoursAgo * 3600),
                                        reason: page.reason))
        }
        entries.append(ArchiveEntry(title: "Invoice 2217", url: "https://billing.example/invoices/2217", spaceId: nil,
                                    spaceName: nil, browser: .chrome, closedAt: now.addingTimeInterval(-6.5 * 3600),
                                    reason: .miniWindow))
        try await model.archive.add(entries)
        await model.reloadArchive()
    }
}
