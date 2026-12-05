import Carbon
import Foundation
import OSAKit

/// Runs AppleScript inside this process: no `osascript`, no child process.
///
/// - One dedicated thread per runner, with its own AppleScript instance (`OSALanguageInstance`), one
///   script at a time. Each driver owns its own runner, so a browser that has stopped answering
///   cannot delay another browser.
/// - `OSAScript` rather than `NSAppleScript`, on purpose: every `NSAppleScript` in a process shares
///   one AppleScript instance, and two threads using it at once get each other's results or error
///   -1751 (measured: 5 failures in 360 runs on six threads). With an instance per thread the same
///   test runs clean, and the runners really do work side by side.
/// - The caller never waits longer than `script.timeout` plus `grace`. If the thread is still inside
///   a script by then the caller gets `ScriptError.timedOut`, and scripts queued behind it time out
///   in turn without being run. The script's own `with timeout` clause is what frees the thread
///   from a browser that does not answer.
/// - Each instance has its own "active procedure". AppleScript calls it now and then while a script
///   runs; the one AppleScript installs by default pumps the event queue, which on a thread other
///   than the main one can wait forever (seen in tests) and in an app would take events meant for
///   the main thread. Ours touches no event queue, and ends a script nobody is waiting for any more.
/// - The thread sleeps on a condition variable between scripts and costs nothing while idle.
public final class AppleScriptRunner: ScriptRunner, @unchecked Sendable {
    private let worker: Worker
    private let grace: TimeInterval

    /// - Parameters:
    ///   - threadName: shown in debuggers and samples.
    ///   - grace: extra seconds the caller waits beyond a script's timeout before giving up on it.
    ///   - compiledCacheLimit: how many reusable scripts keep their compiled form.
    public init(threadName: String = "app.lifeboat.applescript", grace: TimeInterval = 1, compiledCacheLimit: Int = 8) {
        self.worker = Worker(name: threadName, cacheLimit: max(1, compiledCacheLimit))
        self.grace = max(0, grace)
    }

    deinit { worker.stop() }

    public func run(_ script: BrowserScript) async throws -> ScriptValue {
        let job = Job(script: script, deadline: Date().addingTimeInterval(script.timeout))
        let wait = script.timeout + grace
        let outcome: Result<ScriptValue, ScriptError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                job.resumer.install(continuation)
                worker.enqueue(job)
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + wait) {
                    job.resumer.resume(.failure(.timedOut))
                }
            }
        } onCancel: {
            job.resumer.resume(.failure(Self.cancelled))
        }
        if case .failure(let error) = outcome, error == Self.cancelled, Task.isCancelled {
            throw CancellationError()
        }
        return try outcome.get()
    }

    private static let cancelled = ScriptError(number: -128, message: "The request was cancelled.")

    // MARK: Worker thread

    private final class Job: @unchecked Sendable {
        let script: BrowserScript
        let deadline: Date
        let resumer = OnceResumer<Result<ScriptValue, ScriptError>>()

        init(script: BrowserScript, deadline: Date) {
            self.script = script
            self.deadline = deadline
        }
    }

    /// What the active procedure looks at. Set and read on the worker thread only.
    private final class ActiveWatch {
        var job: Job?
        /// The caller has its answer already (it timed out or was cancelled).
        var isAbandoned: Bool { job?.resumer.isFinished ?? false }
    }

    private final class Worker: @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [Job] = []
        private var started = false
        private var stopped = false
        private let name: String
        private let cacheLimit: Int

        init(name: String, cacheLimit: Int) {
            self.name = name
            self.cacheLimit = cacheLimit
        }

        func enqueue(_ job: Job) {
            condition.lock()
            if stopped {
                condition.unlock()
                job.resumer.resume(.failure(AppleScriptRunner.cancelled))
                return
            }
            jobs.append(job)
            if !started {
                started = true
                let thread = Thread { [self] in self.main() }
                thread.name = name
                thread.stackSize = 1 << 20
                thread.qualityOfService = .userInitiated
                thread.start()
            }
            condition.signal()
            condition.unlock()
        }

        func stop() {
            condition.lock()
            stopped = true
            condition.signal()
            condition.unlock()
        }

        private func main() {
            // This thread's own AppleScript instance, and the scripts compiled with it.
            let instance = OSALanguage(forName: "AppleScript").map { OSALanguageInstance(language: $0) }
            let watch = ActiveWatch()
            if let instance {
                let procedure: OSAActiveUPP = { context in
                    guard let context else { return OSErr(noErr) }
                    let watch = Unmanaged<ActiveWatch>.fromOpaque(context).takeUnretainedValue()
                    // -128, "user cancelled": AppleScript stops the script that is running.
                    return watch.isAbandoned ? OSErr(userCanceledErr) : OSErr(noErr)
                }
                // Not retained: `watch` lives until this thread ends, and the instance is used only on this thread.
                _ = OSASetActiveProc(instance.componentInstance, procedure, Unmanaged.passUnretained(watch).toOpaque())
            }
            defer { withExtendedLifetime(watch) {} }
            var cache: [String: OSAScript] = [:]
            var cacheOrder: [String] = []
            while true {
                condition.lock()
                while jobs.isEmpty && !stopped { condition.wait() }
                if stopped {
                    let abandoned = jobs
                    jobs.removeAll()
                    condition.unlock()
                    for job in abandoned { job.resumer.resume(.failure(AppleScriptRunner.cancelled)) }
                    return
                }
                let job = jobs.removeFirst()
                condition.unlock()
                watch.job = job
                autoreleasepool { execute(job, instance: instance, cache: &cache, cacheOrder: &cacheOrder) }
                watch.job = nil
            }
        }

        private func execute(_ job: Job, instance: OSALanguageInstance?, cache: inout [String: OSAScript],
                             cacheOrder: inout [String]) {
            // The caller stopped waiting (timeout or cancellation) while this job sat in the queue.
            if job.resumer.isFinished { return }
            if Date() > job.deadline {
                job.resumer.resume(.failure(.timedOut))
                return
            }

            guard let instance else {
                job.resumer.resume(.failure(ScriptError(number: -1750, message: "AppleScript is not available.")))
                return
            }
            let script: OSAScript
            if job.script.isReusable, let compiled = cache[job.script.source] {
                script = compiled
            } else {
                let fresh = OSAScript(source: job.script.source, from: nil, languageInstance: instance, using: [])
                var info: NSDictionary?
                guard fresh.compileAndReturnError(&info) else {
                    job.resumer.resume(.failure(Self.error(from: info)))
                    return
                }
                script = fresh
                if job.script.isReusable {
                    cache[job.script.source] = fresh
                    cacheOrder.append(job.script.source)
                    while cacheOrder.count > cacheLimit { cache[cacheOrder.removeFirst()] = nil }
                }
            }

            var info: NSDictionary?
            let descriptor = script.executeAndReturnError(&info)
            if let info {
                job.resumer.resume(.failure(Self.error(from: info)))
            } else if let descriptor {
                job.resumer.resume(.success(ScriptValue(descriptor: descriptor)))
            } else {
                job.resumer.resume(.success(.null))
            }
        }

        private static func error(from info: NSDictionary?) -> ScriptError {
            let number = (info?[OSAScriptErrorNumberKey] as? NSNumber)?.intValue ?? -1
            let message = (info?[OSAScriptErrorMessageKey] as? String)
                ?? (info?[OSAScriptErrorBriefMessageKey] as? String) ?? ""
            return ScriptError(number: number, message: message)
        }
    }
}

// MARK: - Reading a reply

extension ScriptValue {
    /// Converts what a script returned. Nested lists keep their shape; `missing value` becomes `.null`.
    public init(descriptor: NSAppleEventDescriptor) {
        self = Self.convert(descriptor, depth: 0)
    }

    private static func code(_ text: String) -> UInt32 {
        text.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static let list = code("list")
    private static let trueType = code("true")
    private static let falseType = code("fals")
    private static let boolean = code("bool")
    private static let integers: Set<UInt32> = [code("long"), code("shor"), code("comp"), code("magn"), code("ucom")]
    private static let reals: Set<UInt32> = [code("doub"), code("sing"), code("exte"), code("ldbl")]
    private static let texts: Set<UInt32> = [code("utxt"), code("utf8"), code("ut16"), code("TEXT"), code("cstr"), code("itxt"), code("sutx")]
    private static let rectangle = code("qdrt")
    private static let record = code("reco")
    private static let int64 = code("comp")

    private static func convert(_ descriptor: NSAppleEventDescriptor, depth: Int) -> ScriptValue {
        let type = descriptor.descriptorType
        if type == list {
            guard depth < 16 else { return .null }
            let count = descriptor.numberOfItems
            var items: [ScriptValue] = []
            items.reserveCapacity(max(0, count))
            if count > 0 {
                for index in 1...count {
                    if let item = descriptor.atIndex(index) {
                        items.append(convert(item, depth: depth + 1))
                    } else {
                        items.append(.null)
                    }
                }
            }
            return .list(items)
        }
        if type == trueType { return .bool(true) }
        if type == falseType { return .bool(false) }
        if type == boolean { return .bool(descriptor.booleanValue) }
        if integers.contains(type) {
            if let wide = descriptor.coerce(toDescriptorType: int64), wide.data.count == MemoryLayout<Int64>.size {
                let value = wide.data.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }
                return .integer(Int(value))
            }
            return .integer(Int(descriptor.int32Value))
        }
        if reals.contains(type) { return .real(descriptor.doubleValue) }
        if texts.contains(type) { return .text(descriptor.stringValue ?? "") }
        if type == rectangle {
            // A QuickDraw rectangle is stored top, left, bottom, right. AppleScript writes it left, top, right, bottom.
            let data = descriptor.data
            guard data.count == 4 * MemoryLayout<Int16>.size else { return .null }
            let parts: [Int] = data.withUnsafeBytes { raw in
                (0..<4).map { Int(raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
            }
            return .list([.integer(parts[1]), .integer(parts[0]), .integer(parts[3]), .integer(parts[2])])
        }
        if type == record, depth < 16, let asList = descriptor.coerce(toDescriptorType: list), asList.descriptorType == list {
            return convert(asList, depth: depth + 1)
        }
        // `missing value`, class names, object references and anything else the drivers never read.
        return .null
    }
}
