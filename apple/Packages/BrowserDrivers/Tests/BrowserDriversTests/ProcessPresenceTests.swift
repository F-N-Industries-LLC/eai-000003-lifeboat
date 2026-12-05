import Foundation
import Testing
@testable import BrowserDrivers

/// The system's list of running applications, the kernel and the clock, all settable.
private final class FakeSystem: @unchecked Sendable {
    private let lock = NSLock()
    private var listedProcess: BrowserProcess?
    private var programs: [Int32: String] = [:]
    private var time = Date(timeIntervalSince1970: 1_000_000)
    private var kernelQuestions = 0

    func list(_ process: BrowserProcess?) { lock.lock(); listedProcess = process; lock.unlock() }
    func run(_ pid: Int32, _ program: String?) { lock.lock(); programs[pid] = program; lock.unlock() }
    func pass(_ seconds: TimeInterval) { lock.lock(); time += seconds; lock.unlock() }
    var asked: Int { lock.lock(); defer { lock.unlock() }; return kernelQuestions }

    func presence() -> ProcessPresence {
        ProcessPresence(
            listed: { [self] _ in lock.lock(); defer { lock.unlock() }; return listedProcess },
            executablePath: { [self] pid in lock.lock(); defer { lock.unlock() }; kernelQuestions += 1; return programs[pid] },
            now: { [self] in lock.lock(); defer { lock.unlock() }; return time })
    }
}

// Measured with Safari 27: as its last window closes, Safari is missing from the list of running
// applications for under a millisecond while its process runs on.
@Suite("Whether a browser is running")
struct ProcessPresenceTests {
    private let safari = "com.apple.Safari"
    private let program = "/Applications/Safari.app/Contents/MacOS/Safari"
    private let process = BrowserProcess(processIdentifier: 501, isFrontmost: true, hasFinishedLaunching: true)

    @Test func aBrowserMissingFromTheListForAMomentIsStillRunning() {
        let system = FakeSystem()
        let presence = system.presence()
        system.list(process)
        system.run(501, program)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == process)

        system.list(nil)
        // The same process as before, with what was last known about it.
        #expect(presence.runningProcess(forBundleIdentifier: safari) == process)
        system.pass(0.3)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == process)

        var back = process
        back.isFrontmost = false
        system.list(back)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == back)
    }

    @Test func aBrowserThatQuitIsGone() {
        let system = FakeSystem()
        let presence = system.presence()
        system.list(process)
        system.run(501, program)
        _ = presence.runningProcess(forBundleIdentifier: safari)

        system.list(nil)
        system.run(501, nil)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == nil)
        // And it stays gone, even if the number is given to a new process of the same program
        // that the system does not list.
        system.run(501, program)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == nil)
    }

    @Test func aProcessNumberGivenToAnotherProgramIsNotTheBrowser() {
        let system = FakeSystem()
        let presence = system.presence()
        system.list(process)
        system.run(501, program)
        _ = presence.runningProcess(forBundleIdentifier: safari)

        system.list(nil)
        system.run(501, "/usr/bin/yes")
        #expect(presence.runningProcess(forBundleIdentifier: safari) == nil)
    }

    @Test func aBrowserOnItsWayOutIsBelievedForHalfASecondAtMost() {
        let system = FakeSystem()
        let presence = system.presence()
        system.list(process)
        system.run(501, program)
        _ = presence.runningProcess(forBundleIdentifier: safari)

        // No longer listed, but its process takes its time to end.
        system.list(nil)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == process)
        system.pass(ProcessPresence.grace + 0.01)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == nil)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == nil)
    }

    @Test func theTimeAllowedStartsAtTheFirstLookThatMissedIt() {
        let system = FakeSystem()
        let presence = system.presence()
        system.list(process)
        system.run(501, program)
        _ = presence.runningProcess(forBundleIdentifier: safari)
        // A long time without anybody looking does not use it up.
        system.pass(3600)
        system.list(nil)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == process)
        // Being listed again in between starts it afresh.
        system.pass(0.4)
        system.list(process)
        _ = presence.runningProcess(forBundleIdentifier: safari)
        system.list(nil)
        system.pass(0.4)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == process)
    }

    @Test func aBrowserNeverSeenIsNotRunningAndTheKernelIsNotAsked() {
        let system = FakeSystem()
        let presence = system.presence()
        system.run(501, program)
        #expect(presence.runningProcess(forBundleIdentifier: safari) == nil)
        #expect(system.asked == 0)
    }

    @Test func theKernelIsAskedOncePerProcessWhileItIsListed() {
        let system = FakeSystem()
        let presence = system.presence()
        system.list(process)
        system.run(501, program)
        for _ in 0..<5 { _ = presence.runningProcess(forBundleIdentifier: safari) }
        #expect(system.asked == 1)
        // A relaunch is a new process.
        system.list(BrowserProcess(processIdentifier: 777))
        system.run(777, program)
        _ = presence.runningProcess(forBundleIdentifier: safari)
        #expect(system.asked == 2)
        system.list(nil)
        #expect(presence.runningProcess(forBundleIdentifier: safari)?.processIdentifier == 777)
    }

    @Test func eachBrowserIsRememberedOnItsOwn() {
        let chrome = BrowserProcess(processIdentifier: 900)
        let presence = ProcessPresence(
            listed: { _ in nil },
            executablePath: { _ in "/somewhere" })
        #expect(presence.runningProcess(forBundleIdentifier: "com.google.Chrome") == nil)
        let listing = Locked<[String: BrowserProcess]>(["com.google.Chrome": chrome, safari: process])
        let both = ProcessPresence(
            listed: { id in listing.withLock { $0[id] } },
            executablePath: { pid in pid == 900 ? "/chrome" : pid == 501 ? "/safari" : nil })
        #expect(both.runningProcess(forBundleIdentifier: "com.google.Chrome") == chrome)
        #expect(both.runningProcess(forBundleIdentifier: safari) == process)
        listing.withLock { $0 = [:] }
        #expect(both.runningProcess(forBundleIdentifier: "com.google.Chrome") == chrome)
        #expect(both.runningProcess(forBundleIdentifier: safari) == process)
    }

    @Test func theRealSystemSaysThisProcessIsNotABrowser() {
        // Nothing is started and nothing is sent: a question about a bundle identifier nobody has.
        #expect(SystemBrowserWorkspace().runningProcess(forBundleIdentifier: "app.lifeboat.tests.no-such-browser") == nil)
    }
}
