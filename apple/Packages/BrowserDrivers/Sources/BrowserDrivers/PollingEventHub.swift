import Foundation

/// Turns a browser that sends no events into a stream of `BrowserEvent`s by polling it.
///
/// - Nothing runs while nobody is listening. The first consumer starts one polling loop; the last one
///   to go away stops it.
/// - While the browser is the frontmost application it is asked once a second, otherwise once every
///   5 seconds. Becoming frontmost, starting and quitting are announced by the system, so the loop
///   reacts to them at once instead of waiting out its interval.
/// - While the browser is not running, nothing is sent to it at all.
/// - A snapshot is passed on only when it differs from the last one passed on.
final class PollingEventHub: @unchecked Sendable {
    struct Handlers: Sendable {
        /// The driver's own `accessStatus()`.
        var accessStatus: @Sendable () async -> AccessStatus
        /// The driver's own `snapshot()`. It hands its result to `offer(_:)` itself.
        var snapshot: @Sendable () async throws -> BrowserSnapshot
        /// Called once each time the browser is seen to have quit, before `.quit` is emitted.
        var browserDidQuit: @Sendable () -> Void
    }

    private struct State {
        var consumers: [UUID: AsyncStream<BrowserEvent>.Continuation] = [:]
        var loop: Task<Void, Never>?
        /// Bumped whenever the loop is stopped, so a loop that is still winding down cannot publish.
        var generation = 0
        var knownRunning: Bool?
        var lastSnapshot: BrowserSnapshot?
        var lastAccess: AccessStatus?
        var settleUntil: Date?
        var handlers: Handlers?
        var isShutDown = false
    }

    private let browser: BrowserID
    private let bundleIdentifier: String
    private let workspace: any BrowserWorkspace
    private let clock: any PollClock
    private let timing: DriverTiming
    private let now: @Sendable () -> Date
    private let state = Locked(State())
    private let waker = Waker()

    init(browser: BrowserID, bundleIdentifier: String, workspace: any BrowserWorkspace, clock: any PollClock,
         timing: DriverTiming, now: @escaping @Sendable () -> Date) {
        self.browser = browser
        self.bundleIdentifier = bundleIdentifier
        self.workspace = workspace
        self.clock = clock
        self.timing = timing
        self.now = now
    }

    func setHandlers(_ handlers: Handlers) {
        state.withLock { $0.handlers = handlers }
    }

    // MARK: Consumers

    func subscribe() -> AsyncStream<BrowserEvent> {
        let id = UUID()
        // A consumer that falls behind keeps only the newest events. Every snapshot carries the full
        // state, so nothing is lost by skipping an older one.
        return AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            let replay: BrowserSnapshot? = state.withLock { state in
                guard !state.isShutDown else { return nil }
                state.consumers[id] = continuation
                if state.loop == nil {
                    let generation = state.generation
                    state.loop = Task { [self] in await run(generation: generation) }
                }
                return state.lastSnapshot
            }
            if state.withLock({ $0.isShutDown }) {
                continuation.finish()
                return
            }
            // A consumer that joins later starts from what the others already know.
            if let replay { continuation.yield(.snapshot(replay)) }
            continuation.onTermination = { [weak self] _ in self?.remove(id) }
        }
    }

    private func remove(_ id: UUID) {
        let finished: Task<Void, Never>? = state.withLock { state in
            state.consumers[id] = nil
            guard state.consumers.isEmpty else { return nil }
            return Self.stopLoop(&state)
        }
        finished?.cancel()
    }

    private static func stopLoop(_ state: inout State) -> Task<Void, Never>? {
        let loop = state.loop
        state.loop = nil
        state.generation += 1
        state.knownRunning = nil
        state.lastSnapshot = nil
        state.lastAccess = nil
        state.settleUntil = nil
        return loop
    }

    /// Ends every stream and stops the loop for good. Called when the driver goes away.
    func shutdown() {
        let (loop, consumers): (Task<Void, Never>?, [AsyncStream<BrowserEvent>.Continuation]) = state.withLock { state in
            state.isShutDown = true
            let consumers = Array(state.consumers.values)
            state.consumers.removeAll()
            state.handlers = nil
            return (Self.stopLoop(&state), consumers)
        }
        loop?.cancel()
        for consumer in consumers { consumer.finish() }
    }

    var consumerCount: Int { state.withLock { $0.consumers.count } }
    var isPolling: Bool { state.withLock { $0.loop != nil } }

    // MARK: Input from the driver

    /// Ask the loop to look again now, for example right after the driver changed something.
    func pollSoon() {
        waker.wake()
    }

    /// A snapshot the driver has just taken, for whatever reason. Passed on if it is news.
    func offer(_ snapshot: BrowserSnapshot) {
        let generation = state.withLock { $0.generation }
        publish(snapshot, generation: generation)
    }

    /// The driver learned the access status. Emits `.accessChanged` when it differs from what
    /// consumers were last told; `announce` also emits when they have been told nothing yet.
    func noteAccess(_ status: AccessStatus, announce: Bool = false) {
        guard status == .granted || status == .denied || status == .notDetermined else { return }
        let (targets, changed): ([AsyncStream<BrowserEvent>.Continuation], Bool) = state.withLock { state in
            guard !state.consumers.isEmpty else { return ([], false) }
            let previous = state.lastAccess
            state.lastAccess = status
            let changed = previous == nil ? announce : previous != status
            return (Array(state.consumers.values), changed)
        }
        if changed { for target in targets { target.yield(.accessChanged(browser, status)) } }
    }

    // MARK: The loop

    private func run(generation: Int) async {
        // A request to look soon that was made while nobody listened is void: the loop looks at once anyway.
        waker.clear()
        let processEvents = workspace.processEvents(forBundleIdentifier: bundleIdentifier)
        let watcher = Task { [weak self] in
            for await event in processEvents {
                guard let self else { return }
                switch event {
                case .launched:
                    self.noteRunning(true, generation: generation)
                    self.waker.wake()
                case .terminated:
                    self.noteRunning(false, generation: generation)
                    self.waker.wake()
                case .activated:
                    self.waker.wake()
                case .deactivated:
                    break
                }
            }
        }
        defer { watcher.cancel() }

        while !Task.isCancelled, isCurrent(generation) {
            let interval: TimeInterval
            if workspace.runningProcess(forBundleIdentifier: bundleIdentifier) != nil {
                noteRunning(true, generation: generation)
                await pollOnce()
                if Task.isCancelled { break }
                let frontmost = workspace.runningProcess(forBundleIdentifier: bundleIdentifier)?.isFrontmost ?? false
                let settling = state.withLock { state in state.settleUntil.map { now() < $0 } ?? false }
                interval = (frontmost || settling) ? timing.frontmostPollInterval : timing.backgroundPollInterval
            } else {
                noteRunning(false, generation: generation)
                interval = timing.absentCheckInterval
            }
            await waker.wait(seconds: interval, clock: clock)
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        state.withLock { $0.generation == generation && !$0.consumers.isEmpty }
    }

    private func pollOnce() async {
        guard let handlers = state.withLock({ $0.handlers }) else { return }
        let status = await handlers.accessStatus()
        noteAccess(status)
        guard status == .granted else { return }
        do {
            // The driver's snapshot() calls offer(_:), which is what reaches the consumers.
            _ = try await handlers.snapshot()
        } catch DriverError.accessDenied {
            noteAccess(.denied)
        } catch DriverError.accessNotDetermined {
            noteAccess(.notDetermined)
        } catch {
            // A browser that is busy, starting or quitting: keep what is known and look again next time.
        }
    }

    /// Records whether the browser is running and emits `.launched` or `.quit` on a change.
    /// The first observation after the loop starts is not a change.
    private func noteRunning(_ running: Bool, generation: Int) {
        var quitHandler: (@Sendable () -> Void)?
        let (targets, events): ([AsyncStream<BrowserEvent>.Continuation], [BrowserEvent]) = state.withLock { state in
            guard state.generation == generation, state.knownRunning != running else { return ([], []) }
            let first = state.knownRunning == nil
            state.knownRunning = running
            var events: [BrowserEvent] = []
            if running {
                if !first {
                    state.settleUntil = now().addingTimeInterval(timing.settlePeriod)
                    events.append(.launched(browser))
                }
            } else {
                state.settleUntil = nil
                if !first {
                    quitHandler = state.handlers?.browserDidQuit
                    events.append(.quit(browser))
                }
                let gone = BrowserSnapshot.notRunning(browser)
                if state.lastSnapshot != gone {
                    state.lastSnapshot = gone
                    events.append(.snapshot(gone))
                }
            }
            return (Array(state.consumers.values), events)
        }
        quitHandler?()
        for event in events { for target in targets { target.yield(event) } }
    }

    private func publish(_ snapshot: BrowserSnapshot, generation: Int) {
        let targets: [AsyncStream<BrowserEvent>.Continuation] = state.withLock { state in
            guard state.generation == generation, !state.consumers.isEmpty, state.lastSnapshot != snapshot else { return [] }
            state.lastSnapshot = snapshot
            return Array(state.consumers.values)
        }
        for target in targets { target.yield(.snapshot(snapshot)) }
    }
}

/// Lets the polling loop sleep for an interval and still be woken early.
final class Waker: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false
    private var waiter: CheckedContinuation<Void, Never>?

    /// Ends the current wait, or the next one if nobody is waiting right now.
    func wake() {
        lock.lock()
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume()
        } else {
            pending = true
            lock.unlock()
        }
    }

    /// Forgets a `wake()` that nobody was waiting for.
    func clear() {
        lock.lock()
        pending = false
        lock.unlock()
    }

    /// Returns after `seconds`, or as soon as `wake()` is called, or when the task is cancelled.
    func wait(seconds: TimeInterval, clock: any PollClock) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.waitForWake() }
            group.addTask { try? await clock.sleep(seconds: seconds) }
            await group.next()
            group.cancelAll()
        }
    }

    private func waitForWake() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if pending {
                    pending = false
                    lock.unlock()
                    continuation.resume()
                } else if Task.isCancelled {
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let waiter = self.waiter
            self.waiter = nil
            lock.unlock()
            waiter?.resume()
        }
    }
}
