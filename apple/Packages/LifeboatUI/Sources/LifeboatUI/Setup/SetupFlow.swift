import BrowserDriverKit
import Foundation
import LifeboatCore

/// The first-launch setup (F1 and specs/001-browser-setup): which browsers were found, which to
/// connect, one sentence before each macOS permission prompt, starting at login offered once,
/// and the Arc import offer. All decisions are the model's; this holds only where the user is.
///
/// - A chosen browser that is not running is started during setup only (the model's
///   `connectBrowser` does that until setup is finished), so macOS can ask right then.
/// - Setup can finish with no browser connected. The sidebar then says so and offers one action.
/// - Private and Incognito windows are never listed: the drivers leave them out.
@MainActor
@Observable
public final class SetupFlow {
    public enum Step: Equatable, Sendable {
        case welcome
        case browsers
        /// The sentence before macOS asks about one browser, and then how it went.
        case permission(BrowserID)
        case finish
    }

    /// How asking for one browser went.
    public enum Outcome: Equatable, Sendable {
        case connected
        /// Refused: the problem and its one fix.
        case problem(ConnectionProblem)
        /// Something went wrong that has no fix of its own.
        case failed(String)
        case skipped
    }

    public private(set) var step: Step = .welcome
    /// The browsers ticked on the browsers step.
    public private(set) var chosen: Set<BrowserID> = []
    public private(set) var outcomes: [BrowserID: Outcome] = [:]
    public private(set) var isWorking = false
    /// "Open Lifeboat when you log in": offered once, here, off until the user turns it on.
    public var startsAtLogin = false
    /// Import the Arc sidebar Lifeboat found once setup is done.
    public var importsArc = true
    /// Set when finishing failed; shown on the last step.
    public private(set) var problem: String?
    /// Called once setup is finished.
    @ObservationIgnored public var onFinish: (@MainActor () -> Void)?

    @ObservationIgnored private let model: LifeboatModel
    @ObservationIgnored private let loginItem: any LoginItemControlling
    @ObservationIgnored private var queue: [BrowserID] = []
    @ObservationIgnored private var hasPreselected = false

    /// Browsers that are always listed, installed or not, so the user learns where to get them.
    public static let alwaysListed: [BrowserID] = [.chrome, .safari]

    public init(model: LifeboatModel, loginItem: any LoginItemControlling) {
        self.model = model
        self.loginItem = loginItem
        startsAtLogin = loginItem.status == .enabled
    }

    // MARK: What the steps show

    /// The rows of the browsers step: every installed browser, then the ones that are always
    /// listed but missing ("Not installed", with the button that fixes it).
    public var rows: [SetupBrowserRow] {
        let all = model.setup.browsers
        let installed = all.filter(\.isInstalled)
        let missing = all.filter { !$0.isInstalled && Self.alwaysListed.contains($0.id) }
        return installed + missing
    }

    public func row(_ browser: BrowserID) -> SetupBrowserRow? {
        model.setup.browsers.first { $0.id == browser }
    }

    /// The browsers that will be connected, in the order they are listed.
    public var chosenInOrder: [BrowserID] {
        rows.filter { $0.isInstalled && chosen.contains($0.id) }.map(\.id)
    }

    /// The label of the browsers step's button.
    public var browsersButtonTitle: String {
        chosenInOrder.isEmpty ? "Continue Without a Browser" : "Continue"
    }

    /// True when Lifeboat found Arc's sidebar file, so the last step offers to import it.
    public var offersArcImport: Bool {
        model.arcSidebarIsAvailable && model.isEnabled(.arcImport)
    }

    /// The browsers that ended up connected.
    public var connectedNames: [String] {
        model.connections.filter { $0.isConnected && $0.isInstalled && $0.hasDriver }.map(\.descriptor.displayName)
    }

    /// One line for the last step.
    public var summary: String {
        let names = connectedNames
        switch names.count {
        case 0: return "No browser is connected. Lifeboat keeps running, and you can connect one any time in Settings, Browsers."
        case 1: return "\(names[0]) is connected."
        default: return "\(names.dropLast().joined(separator: ", ")) and \(names.last!) are connected."
        }
    }

    // MARK: Moving through

    public func begin() {
        preselectIfNeeded()
        step = .browsers
    }

    /// Ticks every installed browser the first time the list is shown.
    private func preselectIfNeeded() {
        guard !hasPreselected else { return }
        hasPreselected = true
        chosen = Set(rows.filter(\.isInstalled).map(\.id))
    }

    public func setChosen(_ browser: BrowserID, _ isChosen: Bool) {
        guard row(browser)?.isInstalled == true else { return }
        if isChosen { chosen.insert(browser) } else { chosen.remove(browser) }
    }

    /// Leaves the browsers step: each chosen browser gets its sentence in turn.
    public func continueFromBrowsers() {
        preselectIfNeeded()
        // A browser ticked off here is not contacted; one that is already connected is let go.
        for row in rows where row.isChosen && !chosen.contains(row.id) {
            try? model.disconnectBrowser(row.id)
        }
        queue = chosenInOrder
        advance()
    }

    private func advance() {
        if queue.isEmpty {
            step = .finish
        } else {
            step = .permission(queue.removeFirst())
        }
    }

    /// The sentence shown before macOS asks about `browser` (F1 requirement 2), plus what will
    /// happen when the browser is not running.
    public func explanation(for browser: BrowserID) -> String {
        model.permissionExplanation(for: browser) ?? ""
    }

    public func launchNote(for browser: BrowserID) -> String? {
        guard let row = row(browser), row.isInstalled, !row.isRunning else { return nil }
        return "\(row.browser.displayName) is not open. Lifeboat will open it now so macOS can ask you."
    }

    /// The user read the sentence and clicked Continue: the browser is connected, which starts it
    /// if need be and makes macOS ask. Connected moves on by itself; a refusal stays on screen
    /// with its one fix.
    public func allow(_ browser: BrowserID) async {
        guard step == .permission(browser), !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await model.connectBrowser(browser)
        } catch {
            // The outcome below says what happened; nothing else to do.
        }
        await model.refreshBrowsers()
        if let row = row(browser), row.status == .connected || row.status == .connectedNotRunning {
            outcomes[browser] = .connected
            advance()
        } else if let problem = row(browser)?.problem {
            outcomes[browser] = .problem(problem)
        } else {
            outcomes[browser] = .failed("Lifeboat could not connect to \(BrowserCatalogNames.name(of: browser)).")
        }
    }

    /// Carries out the one fix shown for a refused browser.
    public func fix(_ browser: BrowserID) async {
        guard case .problem(let problem)? = outcomes[browser] else { return }
        await model.run { try await model.performFix(for: problem) }
        if problem.fix?.kind == .requestAccess { await allow(browser) }
    }

    /// Moves on from a browser without connecting it, or after its refusal.
    public func skip(_ browser: BrowserID) {
        guard step == .permission(browser) else { return }
        if outcomes[browser] == nil { outcomes[browser] = .skipped }
        advance()
    }

    /// Finishes setup. Starting at login is offered once, here; whatever the answer, it is not
    /// offered again (settings can still change it). With no browser connected setup still
    /// finishes.
    public func finish() async {
        guard step == .finish, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        if startsAtLogin != (loginItem.status == .enabled) {
            do { try loginItem.setEnabled(startsAtLogin) } catch { problem = (error as? LoginItemError)?.message }
        }
        model.markStartAtLoginOffered()
        do {
            if model.connections.contains(where: { $0.hasDriver && $0.isInstalled && $0.isConnected }) {
                try model.finishSetup()
            } else {
                // The model asks for a browser before it finishes; the setup spec lets the user
                // finish without one, so the step is recorded directly.
                model.store.updateDevice { $0.setupCompleted = true }
                await model.refreshBrowsers()
            }
        } catch {
            problem = LifeboatModel.describe(error)
            return
        }
        let importsNow = offersArcImport && importsArc
        onFinish?()
        if importsNow {
            await model.run { try await model.perform(CommandCatalog.ID.arcImportStart) }
        }
    }

    /// Goes back one step from the browsers list.
    public func back() {
        if step == .browsers { step = .welcome }
    }
}
