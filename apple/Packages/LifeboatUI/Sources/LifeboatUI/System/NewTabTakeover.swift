import AppKit
import ApplicationServices
import Carbon.HIToolbox
import LifeboatCore

// The command bar taking over Cmd+T while a connected browser is in front (F7 requirement 2,
// build document section 8: "Cmd+T takeover is an event tap that acts only while a connected
// browser is frontmost").
//
// How it stays safe:
// - The tap exists only while the option is on. It is created when the user turns the option
//   on, after one sentence saying why Accessibility access is needed, and taken down when the
//   option goes off, the command bar is switched off, or Lifeboat quits.
// - It runs on a thread of its own, never on the main thread, and looks only at key-down events.
//   Every key but Cmd+T is passed on at once without a question asked.
// - For Cmd+T it asks the main thread whether the app in front is a connected browser. If the
//   main thread does not answer within `answerWindow` (Lifeboat is busy or hung), the key goes to
//   the browser. If the system disables the tap (it does so when a tap is too slow), the key goes
//   to the browser while it is off, and the tap is switched back on and the event counted.
// - Lifeboat decides only for processes of browsers the user connected: in any other app Cmd+T is
//   untouched.

// MARK: - Accessibility trust

/// Whether macOS lets Lifeboat watch and filter key presses (Privacy & Security, Accessibility).
@MainActor
public protocol AccessibilityTrust: AnyObject {
    var isTrusted: Bool { get }
    /// Shows macOS's own request. Call only after Lifeboat's sentence saying why.
    func requestTrust()
}

@MainActor
public final class SystemAccessibilityTrust: AccessibilityTrust {
    public init() {}
    public var isTrusted: Bool { AXIsProcessTrusted() }
    public func requestTrust() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}

@MainActor
public final class FakeAccessibilityTrust: AccessibilityTrust {
    public var isTrusted: Bool
    /// What a request turns `isTrusted` into: the user's answer.
    public var trustAfterRequest: Bool
    public private(set) var requestCount = 0

    public init(isTrusted: Bool = false, trustAfterRequest: Bool = true) {
        self.isTrusted = isTrusted
        self.trustAfterRequest = trustAfterRequest
    }

    public func requestTrust() {
        requestCount += 1
        isTrusted = trustAfterRequest
    }
}

// MARK: - The key tap

/// One key press as the tap sees it.
public struct TappedKey: Equatable, Sendable {
    public var keyCode: Int
    /// The characters the key types with the current layout, ignoring modifiers. May be empty.
    public var characters: String
    public var modifiers: Shortcut.Modifiers
    /// The process the key goes to. 0 when the system does not say.
    public var targetProcess: pid_t

    public init(keyCode: Int, characters: String, modifiers: Shortcut.Modifiers, targetProcess: pid_t) {
        self.keyCode = keyCode
        self.characters = characters
        self.modifiers = modifiers
        self.targetProcess = targetProcess
    }

    /// Cmd+T, for a process.
    public static func commandT(to process: pid_t) -> TappedKey {
        TappedKey(keyCode: kVK_ANSI_T, characters: "t", modifiers: .command, targetProcess: process)
    }

    /// Cmd and T, and no other modifier. With a layout that types something else on that key, the
    /// character decides; without characters, the key's position does.
    public var isCommandT: Bool {
        guard modifiers == .command else { return false }
        if !characters.isEmpty { return characters.lowercased() == "t" }
        return keyCode == kVK_ANSI_T
    }
}

public enum KeyTapVerdict: Equatable, Sendable {
    /// The key goes on to the app it was meant for.
    case pass
    /// Lifeboat handled it; the app never sees it.
    case consume
}

/// A running tap.
public protocol KeyTap: AnyObject, Sendable {
    var isEnabled: Bool { get }
    /// How often the system switched the tap off (too slow, or secure input) since it started.
    var disabledCount: Int { get }
    func invalidate()
}

/// Makes taps. Returns nil when the system refuses one (no Accessibility access).
@MainActor
public protocol KeyTapProviding: AnyObject {
    func makeKeyTap(_ decide: @escaping @Sendable (TappedKey) -> KeyTapVerdict) -> (any KeyTap)?
}

/// A CGEventTap on a thread of its own.
@MainActor
public final class SystemKeyTaps: KeyTapProviding {
    public init() {}

    public func makeKeyTap(_ decide: @escaping @Sendable (TappedKey) -> KeyTapVerdict) -> (any KeyTap)? {
        EventTapThread.start(decide: decide)
    }
}

/// The real tap. Its run loop is on its own thread, so a busy main thread never delays typing in
/// other apps; only Cmd+T in a connected browser waits for the main thread, and never longer
/// than `NewTabGate.answerWindow`.
final class EventTapThread: Thread, KeyTap, @unchecked Sendable {
    private let decide: @Sendable (TappedKey) -> KeyTapVerdict
    private let lock = NSLock()
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    private var disabled = 0
    private let ready = DispatchSemaphore(value: 0)

    private init(decide: @escaping @Sendable (TappedKey) -> KeyTapVerdict) {
        self.decide = decide
        super.init()
        name = "app.lifeboat.newtab-tap"
        qualityOfService = .userInteractive
    }

    static func start(decide: @escaping @Sendable (TappedKey) -> KeyTapVerdict) -> EventTapThread? {
        let thread = EventTapThread(decide: decide)
        thread.start()
        thread.ready.wait()
        guard thread.isEnabled else {
            thread.invalidate()
            return nil
        }
        return thread
    }

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let port else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

    var disabledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return disabled
    }

    override func main() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let thread = Unmanaged<EventTapThread>.fromOpaque(context).takeUnretainedValue()
            return thread.handle(type: type, event: event)
        }, userInfo: context)
        guard let created else {
            ready.signal()
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        lock.lock()
        port = created
        runLoop = loop
        lock.unlock()
        ready.signal()
        CFRunLoopRun()
        CFRunLoopRemoveSource(loop, source, .commonModes)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // While it was off every key went to its app; switch it back on and say so.
            lock.lock()
            disabled += 1
            let port = self.port
            lock.unlock()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        case .keyDown:
            let press = Self.press(from: event)
            // Only Cmd+T is ever looked at more closely; everything else passes untouched.
            guard press.isCommandT else { return Unmanaged.passUnretained(event) }
            return decide(press) == .consume ? nil : Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    static func press(from event: CGEvent) -> TappedKey {
        let flags = event.flags
        var modifiers: Shortcut.Modifiers = []
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &buffer)
        let characters = String(utf16CodeUnits: buffer, count: max(0, min(length, 4)))
        let target = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID))
        return TappedKey(keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)), characters: characters,
                        modifiers: modifiers, targetProcess: target)
    }

    func invalidate() {
        lock.lock()
        let port = self.port
        let loop = runLoop
        self.port = nil
        runLoop = nil
        lock.unlock()
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop { CFRunLoopStop(loop) }
    }
}

/// Taps that are driven by hand, for demo mode and the tests. `press` delivers a key from a
/// background thread, exactly as the real tap does.
@MainActor
public final class FakeKeyTaps: KeyTapProviding {
    public final class Tap: KeyTap, @unchecked Sendable {
        let decide: @Sendable (TappedKey) -> KeyTapVerdict
        private let lock = NSLock()
        private var enabled = true
        private var disabled = 0

        init(decide: @escaping @Sendable (TappedKey) -> KeyTapVerdict) { self.decide = decide }

        public var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return enabled }
        public var disabledCount: Int { lock.lock(); defer { lock.unlock() }; return disabled }
        public func invalidate() { lock.lock(); enabled = false; lock.unlock() }

        /// The system switching the tap off for a moment: keys pass while it is off.
        public func simulateSystemDisable() { lock.lock(); disabled += 1; lock.unlock() }
    }

    /// Refuse to make a tap, as the system does without Accessibility access.
    public var refuses = false
    public private(set) var taps: [Tap] = []

    public init() {}

    public func makeKeyTap(_ decide: @escaping @Sendable (TappedKey) -> KeyTapVerdict) -> (any KeyTap)? {
        guard !refuses else { return nil }
        let tap = Tap(decide: decide)
        taps.append(tap)
        return tap
    }

    /// The tap that is running, if any.
    public var live: Tap? { taps.last { $0.isEnabled } }

    /// Presses a key while `live` is running. Nil when no tap is running: the key simply reaches its app.
    public func press(_ key: TappedKey) async -> KeyTapVerdict {
        guard let tap = live else { return .pass }
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: tap.decide(key))
            }
        }
    }
}

// MARK: - The decision

/// Answers, on the tap's thread, whether a Cmd+T is Lifeboat's. It asks the main thread, which
/// knows the connections and the settings, and waits at most `answerWindow` for the answer.
final class NewTabGate: @unchecked Sendable {
    /// How long a Cmd+T may wait for the main thread. A hung Lifeboat costs the browser at most this.
    static let answerWindow: TimeInterval = 0.25

    /// On the main thread: should Lifeboat take this Cmd+T? It must not block. When it answers
    /// true it also opens the command bar.
    typealias Responder = @MainActor @Sendable (TappedKey) -> Bool

    private let responder: Responder
    private let window: TimeInterval
    private let lock = NSLock()
    private var counts = (asked: 0, taken: 0, timedOut: 0)

    init(answerWindow: TimeInterval = NewTabGate.answerWindow, responder: @escaping Responder) {
        self.window = answerWindow
        self.responder = responder
    }

    var takenCount: Int { lock.lock(); defer { lock.unlock() }; return counts.taken }
    var timedOutCount: Int { lock.lock(); defer { lock.unlock() }; return counts.timedOut }

    /// Called on the tap's thread for every Cmd+T.
    func decide(_ press: TappedKey) -> KeyTapVerdict {
        guard press.isCommandT else { return .pass }
        if Thread.isMainThread {
            // Never wait for ourselves.
            return MainActor.assumeIsolated { responder(press) } ? .consume : .pass
        }
        let answer = Answer()
        let semaphore = DispatchSemaphore(value: 0)
        let responder = self.responder
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // Too late: the key has already gone to the browser, so Lifeboat does nothing.
                guard answer.claim() else { return }
                answer.take = responder(press)
                semaphore.signal()
            }
        }
        lock.lock(); counts.asked += 1; lock.unlock()
        if semaphore.wait(timeout: .now() + window) == .timedOut {
            if answer.abandon() {
                lock.lock(); counts.timedOut += 1; lock.unlock()
                return .pass
            }
            // The main thread claimed the answer just as the time ran out: wait for it to finish.
            semaphore.wait()
        }
        if answer.take {
            lock.lock(); counts.taken += 1; lock.unlock()
            return .consume
        }
        return .pass
    }

    /// One question to the main thread. Either the main thread claims it in time, or the tap
    /// abandons it; never both.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var state = 0 // 0 open, 1 claimed by the main thread, 2 abandoned by the tap
        var take = false

        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard state == 0 else { return false }
            state = 1
            return true
        }

        func abandon() -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard state == 0 else { return false }
            state = 2
            return true
        }
    }
}

// MARK: - The controller

/// Keeps the tap in line with the settings. The tap exists only while the Cmd+T option is on and
/// the command bar is switched on, and only once Accessibility access is given.
@MainActor
@Observable
public final class NewTabTakeover {
    public enum State: Equatable, Sendable {
        /// The option is off. No tap exists.
        case off
        /// The option is on, but Accessibility access has not been given. Settings shows the
        /// sentence and the button that asks macOS.
        case needsAccess
        /// macOS has been asked; the tap starts as soon as access is given.
        case waitingForAccess
        /// The tap is running.
        case active
        /// The system refused the tap although access looks given. Cmd+T stays the browser's.
        case failed(String)
    }

    public private(set) var state: State = .off
    /// The sentence shown before macOS is asked (F1 requirement 2).
    public static let accessExplanation =
        "To open the command bar when you press ⌘T in a connected browser, Lifeboat needs Accessibility access. It looks only for ⌘T and lets every other key through untouched."
    public static let waitingExplanation =
        "Switch Lifeboat on under Accessibility in System Settings. ⌘T opens the command bar as soon as you do."
    public static let failedExplanation =
        "macOS did not let Lifeboat watch for ⌘T, so ⌘T still opens a new tab. Check Lifeboat under Accessibility in System Settings."

    @ObservationIgnored private let model: LifeboatModel
    @ObservationIgnored private let trust: any AccessibilityTrust
    @ObservationIgnored private let taps: any KeyTapProviding
    @ObservationIgnored private let processes: @MainActor (pid_t) -> String?
    @ObservationIgnored private let frontmost: FrontmostApp
    @ObservationIgnored private var tap: (any KeyTap)?
    @ObservationIgnored private var gate: NewTabGate?
    @ObservationIgnored private var loop: ObservationLoop?
    @ObservationIgnored private var accessPoll: Task<Void, Never>?
    /// How long a Cmd+T waits for the main thread before it goes to the browser. Read when the
    /// tap is made. A test on a loaded machine may lengthen it; the fail-safe test keeps the default.
    @ObservationIgnored public var answerWindow: TimeInterval

    /// - Parameter processes: the bundle identifier of a running process; the real one asks NSRunningApplication.
    public init(model: LifeboatModel, trust: any AccessibilityTrust, taps: any KeyTapProviding, frontmost: FrontmostApp,
                processes: @escaping @MainActor (pid_t) -> String? = NewTabTakeover.bundleIdentifier(ofProcess:),
                answerWindow: TimeInterval = 0.25) {
        self.model = model
        self.trust = trust
        self.taps = taps
        self.frontmost = frontmost
        self.processes = processes
        self.answerWindow = answerWindow
    }

    public static func bundleIdentifier(ofProcess process: pid_t) -> String? {
        NSRunningApplication(processIdentifier: process)?.bundleIdentifier
    }

    /// True when the settings ask for the takeover.
    public var isWanted: Bool {
        model.settings.isEnabled(.commandBar) && model.settings.commandBarReplacesNewTab
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        accessPoll?.cancel()
        accessPoll = nil
        removeTap()
        state = .off
    }

    /// Follows the settings. Never asks macOS by itself: turning the option on shows the sentence
    /// first, and `requestAccess()` is what the user's click calls.
    public func sync() {
        guard isWanted else {
            accessPoll?.cancel()
            accessPoll = nil
            removeTap()
            state = .off
            return
        }
        if tap != nil { return }
        if trust.isTrusted {
            installTap()
        } else if state != .waitingForAccess {
            state = .needsAccess
        }
    }

    /// The user agreed after reading the sentence: macOS shows its request, and the tap starts as
    /// soon as access is given (checked every second for two minutes, and whenever settings opens).
    public func requestAccess() {
        guard isWanted else { return }
        trust.requestTrust()
        if trust.isTrusted {
            installTap()
            return
        }
        state = .waitingForAccess
        accessPoll?.cancel()
        accessPoll = Task { [weak self] in
            for _ in 0..<120 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.trust.isTrusted {
                    self.installTap()
                    return
                }
            }
        }
    }

    /// Checks again whether access has been given, for when the user comes back from System Settings.
    public func recheckAccess() {
        guard isWanted, tap == nil else { return }
        if trust.isTrusted { installTap() }
    }

    /// The running tap, for settings to show whether the system switched it off.
    public var tapDisabledCount: Int { tap?.disabledCount ?? 0 }

    private func installTap() {
        accessPoll?.cancel()
        accessPoll = nil
        removeTap()
        let model = self.model
        let processes = self.processes
        let frontmost = self.frontmost
        let gate = NewTabGate(answerWindow: answerWindow) { press in
            // The process the key goes to; failing that, the app in front.
            let bundle = (press.targetProcess > 0 ? processes(press.targetProcess) : nil) ?? frontmost.bundleIdentifier
            guard model.commandBarTakesNewTab(frontmostBundleIdentifier: bundle) else { return false }
            Task { @MainActor in _ = await model.handleNewTabShortcut(frontmostBundleIdentifier: bundle) }
            return true
        }
        guard let made = taps.makeKeyTap({ gate.decide($0) }) else {
            state = .failed(Self.failedExplanation)
            return
        }
        self.gate = gate
        tap = made
        state = .active
    }

    private func removeTap() {
        tap?.invalidate()
        tap = nil
        gate = nil
    }
}
