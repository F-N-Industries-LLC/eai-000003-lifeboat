import Foundation

/// A value guarded by a lock. Every driver keeps its small mutable state in one of these, so no
/// driver method ever waits on another across a suspension point.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    var current: Value { withLock { $0 } }
}

/// Resumes a continuation exactly once, whichever of several racing parties gets there first
/// (the worker, the watchdog timer, or task cancellation).
final class OnceResumer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var early: Value?
    private var finished = false

    /// True once a result has been delivered or recorded.
    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    func install(_ continuation: CheckedContinuation<Value, Never>) {
        lock.lock()
        if let early {
            self.early = nil
            lock.unlock()
            continuation.resume(returning: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// Returns true when this call was the one that delivered the result.
    @discardableResult
    func resume(_ value: Value) -> Bool {
        lock.lock()
        if finished {
            lock.unlock()
            return false
        }
        finished = true
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(returning: value)
        } else {
            early = value
            lock.unlock()
        }
        return true
    }
}

/// Runs blocking work on a background thread and stops waiting for it after `seconds`.
/// The work itself is not interrupted (system calls cannot be), only abandoned.
func withDeadline<Value: Sendable>(
    seconds: TimeInterval, _ work: @escaping @Sendable () -> Value
) async -> Value? {
    let resumer = OnceResumer<Value?>()
    DispatchQueue.global(qos: .userInitiated).async { resumer.resume(work()) }
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) { resumer.resume(nil) }
    return await withCheckedContinuation { resumer.install($0) }
}

/// Lets one caller at a time through an asynchronous section, in arrival order. A driver takes its
/// snapshots through one of these, so each is folded into what the driver remembers in the order
/// the browser answered.
final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<Result>(_ body: () async throws -> Result) async rethrows -> Result {
        await enter()
        defer { leave() }
        return try await body()
    }

    private func enter() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if busy {
                waiters.append(continuation)
                lock.unlock()
            } else {
                busy = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    private func leave() {
        lock.lock()
        if waiters.isEmpty {
            busy = false
            lock.unlock()
        } else {
            let next = waiters.removeFirst()
            lock.unlock()
            next.resume()
        }
    }
}
