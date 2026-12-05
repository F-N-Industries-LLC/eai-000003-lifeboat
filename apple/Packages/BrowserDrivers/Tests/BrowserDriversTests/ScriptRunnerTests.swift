import Foundation
import Testing
@testable import BrowserDrivers

@Suite("Script values and AppleScript text")
struct ScriptValueTests {
    @Test func readsTextAndNumbersAlike() {
        #expect(ScriptValue.text("123").textValue == "123")
        #expect(ScriptValue.integer(123).textValue == "123")
        #expect(ScriptValue.real(123).textValue == "123")
        #expect(ScriptValue.null.textValue == nil)
        #expect(ScriptValue.text(" 42 ").intValue == 42)
        #expect(ScriptValue.real(7.6).intValue == 8)
        #expect(ScriptValue.real(.infinity).intValue == nil)
        #expect(ScriptValue.bool(true).boolValue == true)
        #expect(ScriptValue.text("false").boolValue == false)
        #expect(ScriptValue.integer(0).boolValue == false)
        #expect(ScriptValue.text("maybe").boolValue == nil)
        #expect(ScriptValue.list([1, 2]).listValue == [.integer(1), .integer(2)])
        #expect(ScriptValue.text("x").listValue == nil)
    }

    @Test func literalsBuildTheSameValues() {
        let value: ScriptValue = ["a", 1, 2.5, true, nil, [false]]
        #expect(value == .list([.text("a"), .integer(1), .real(2.5), .bool(true), .null, .list([.bool(false)])]))
    }

    @Test func stringsAreQuotedSoNothingCanEscape() {
        #expect(AppleScriptLiteral.string("plain") == "\"plain\"")
        #expect(AppleScriptLiteral.string("say \"hi\"") == "\"say \\\"hi\\\"\"")
        #expect(AppleScriptLiteral.string("back\\slash") == "\"back\\\\slash\"")
        // A line break or other control character can never end the line the value is written on.
        #expect(AppleScriptLiteral.string("a\nb\rc\u{2028}d\u{0}e") == "\"abcde\"")
        #expect(AppleScriptLiteral.string("ünï — ✓") == "\"ünï — ✓\"")
        // The classic attempt: close the string and add a command.
        let attack = "https://x.test/\" & (do shell script \"id\") & \""
        let literal = AppleScriptLiteral.string(attack)
        #expect(literal.hasPrefix("\"") && literal.hasSuffix("\""))
        #expect(!literal.dropFirst().dropLast().replacingOccurrences(of: "\\\"", with: "").contains("\""))
    }

    @Test func boundsAreLeftTopRightBottom() {
        #expect(AppleScriptLiteral.bounds(WindowFrame(x: 10, y: 20, width: 300, height: 400)) == "{10, 20, 310, 420}")
        #expect(AppleScriptLiteral.bounds(WindowFrame(x: -1280.4, y: 0.6, width: 99.5, height: 0)) == "{-1280, 1, -1180, 2}")
        // Values that are not numbers cannot trap or produce nonsense.
        #expect(AppleScriptLiteral.bounds(WindowFrame(x: .nan, y: .infinity, width: 1e12, height: -5)) == "{0, 0, 100000, 1}")
    }

    @Test func timeoutsAreWholeSecondsAtLeastOne() {
        #expect(AppleScriptLiteral.timeoutSeconds(0.2) == 1)
        #expect(AppleScriptLiteral.timeoutSeconds(2.1) == 3)
        #expect(AppleScriptLiteral.timeoutSeconds(5) == 5)
    }
}

@Suite("Mapping script failures onto driver errors")
struct DriverErrorMappingTests {
    @Test(arguments: [
        (-1743, DriverError.accessDenied),
        (-1744, DriverError.accessNotDetermined),
        (-600, DriverError.notRunning),
        (-609, DriverError.notRunning),
        (-1712, DriverError.timedOut),
        (-1711, DriverError.timedOut),
        (-10814, DriverError.notInstalled),
        (-1708, DriverError.unsupported("Apple Events")),
        (-1717, DriverError.unsupported("Apple Events")),
    ])
    func knownNumbers(number: Int, expected: DriverError) {
        #expect(DriverError(scriptError: ScriptError(number: number)) == expected)
        // The kind of object addressed does not change these.
        #expect(DriverError(scriptError: ScriptError(number: number), target: .tab) == expected)
    }

    @Test func missingObjectsAreNamedByWhatWasAddressed() {
        for number in [-1728, -1719] {
            let error = ScriptError(number: number, message: "Can’t get tab id 7.")
            #expect(DriverError(scriptError: error, target: .tab) == .tabNotFound)
            #expect(DriverError(scriptError: error, target: .window) == .windowNotFound)
            #expect(DriverError(scriptError: error, target: .browser) == .failed("Can’t get tab id 7. (\(number))"))
        }
    }

    @Test func anythingElseKeepsItsMessageAndNumber() {
        #expect(DriverError(scriptError: ScriptError(number: -2741, message: "Expected expression."))
            == .failed("Expected expression. (-2741)"))
        #expect(DriverError(scriptError: ScriptError(number: -50)) == .failed("error -50"))
    }

    @Test func otherErrorsPassThrough() {
        #expect(DriverError(underlying: DriverError.windowNotFound) == .windowNotFound)
        #expect(DriverError(underlying: ScriptError.timedOut) == .timedOut)
        #expect(DriverError(underlying: CancellationError()) == .failed("Cancelled."))
    }

    @Test func consentStatusCodes() {
        #expect(AutomationConsent(status: 0) == .granted)
        #expect(AutomationConsent(status: -1743) == .denied)
        #expect(AutomationConsent(status: -1744) == .notDetermined)
        #expect(AutomationConsent(status: -600) == .targetNotRunning)
        #expect(AutomationConsent(status: -1712) == .unknown(-1712))
        #expect(AutomationConsent.granted.accessStatus == .granted)
        #expect(AutomationConsent.denied.accessStatus == .denied)
        #expect(AutomationConsent.notDetermined.accessStatus == .notDetermined)
        #expect(AutomationConsent.targetNotRunning.accessStatus == .browserNotRunning)
        #expect(AutomationConsent.unknown(-1).accessStatus == .notDetermined)
    }
}

/// The real runner, with AppleScript that talks to no application: nothing here sends an Apple Event
/// to another process, so no consent prompt can appear.
@Suite("AppleScript runner", .timeLimit(.minutes(1)))
struct AppleScriptRunnerTests {
    private func script(_ source: String, timeout: TimeInterval = 5, reusable: Bool = false) -> BrowserScript {
        BrowserScript(label: "test", source: source, timeout: timeout, isReusable: reusable)
    }

    @Test func convertsANestedReply() async throws {
        let runner = AppleScriptRunner()
        let value = try await runner.run(script(
            "return {\"a\", 1, 2.5, true, false, missing value, {1, {\"x\", \"y\"}}, {}, \"ünï — ✓\"}"))
        #expect(value == ["a", 1, 2.5, true, false, nil, [1, ["x", "y"]], [], "ünï — ✓"])
    }

    @Test func aListOfFiveHundredTabsComesBackWhole() async throws {
        let runner = AppleScriptRunner()
        let value = try await runner.run(script("""
        set titles to {}
        repeat with i from 1 to 500
        \tset end of titles to "Tab " & i
        end repeat
        return {titles, count of titles}
        """))
        let parts = try #require(value.listValue)
        #expect(parts[0].listValue?.count == 500)
        #expect(parts[0].listValue?.last == .text("Tab 500"))
        #expect(parts[1] == .integer(500))
    }

    @Test func reportsTheErrorNumber() async {
        let runner = AppleScriptRunner()
        await #expect(throws: ScriptError(number: -1743, message: "Not allowed.")) {
            try await runner.run(script("error \"Not allowed.\" number -1743"))
        }
    }

    @Test func reportsAScriptThatDoesNotCompile() async {
        let runner = AppleScriptRunner()
        do {
            _ = try await runner.run(script("this is not ( AppleScript"))
            Issue.record("expected an error")
        } catch let error as ScriptError {
            #expect(error.number <= -2700 && error.number >= -2799)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func aReusableScriptKeepsWorkingFromItsCompiledForm() async throws {
        let runner = AppleScriptRunner(compiledCacheLimit: 1)
        let counter = script("return 6 * 7", reusable: true)
        for _ in 0..<3 { #expect(try await runner.run(counter) == .integer(42)) }
        // A second reusable script pushes the first out of a cache of one; both still run.
        #expect(try await runner.run(script("return \"other\"", reusable: true)) == .text("other"))
        #expect(try await runner.run(counter) == .integer(42))
    }

    @Test func scriptsRunOneAtATimeInOrder() async throws {
        let runner = AppleScriptRunner()
        let results = try await withThrowingTaskGroup(of: (Int, ScriptValue).self) { group in
            for i in 0..<8 {
                group.addTask { (i, try await runner.run(BrowserScript(label: "n", source: "return \(i)", timeout: 5))) }
            }
            var collected: [Int: ScriptValue] = [:]
            for try await (i, value) in group { collected[i] = value }
            return collected
        }
        for i in 0..<8 { #expect(results[i] == .integer(i)) }
    }

    @Test func runnersForDifferentBrowsersWorkSideBySide() async throws {
        // One runner per driver, each on its own thread with its own AppleScript instance. Sharing one
        // instance between threads mixes up results; this is the regression test for that.
        let runners = (0..<5).map { AppleScriptRunner(threadName: "test.runner.\($0)") }
        let wrong = try await withThrowingTaskGroup(of: Int.self) { group in
            for (r, runner) in runners.enumerated() {
                group.addTask {
                    var wrong = 0
                    for i in 0..<40 {
                        let source = """
                        delay 0.005
                        set made to {}
                        repeat with n from 1 to 30
                        \tset end of made to "r\(r)-" & n
                        end repeat
                        return {\(r), \(i), made}
                        """
                        let value = try await runner.run(BrowserScript(label: "side", source: source, timeout: 10))
                        let parts = value.listValue ?? []
                        if parts.count != 3 || parts[0] != .integer(r) || parts[1] != .integer(i)
                            || parts[2].listValue?.count != 30 || parts[2].listValue?.last != .text("r\(r)-30") {
                            wrong += 1
                        }
                    }
                    return wrong
                }
            }
            var total = 0
            for try await count in group { total += count }
            return total
        }
        #expect(wrong == 0)
    }

    @Test func aScriptThatOverrunsItsTimeoutDoesNotHoldTheCaller() async {
        let runner = AppleScriptRunner(grace: 0.2)
        let started = Date()
        // `delay` stands in for a browser that has stopped answering.
        await #expect(throws: ScriptError.timedOut) {
            try await runner.run(script("delay 3\nreturn \"late\"", timeout: 0.3))
        }
        let waited = Date().timeIntervalSince(started)
        #expect(waited >= 0.4 && waited < 2.0)
    }

    @Test func aRunawayScriptIsStoppedOnceNobodyWaitsForIt() async throws {
        let runner = AppleScriptRunner(grace: 0.1)
        await #expect(throws: ScriptError.timedOut) {
            try await runner.run(script("repeat\n\tset x to 1\nend repeat", timeout: 0.3))
        }
        // The loop would never end by itself. The runner's thread is free again shortly after.
        let started = Date()
        #expect(try await runner.run(script("return \"free\"", timeout: 10)) == .text("free"))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func aLongScriptOnABackgroundThreadDoesNotWaitOnAnEventQueue() async throws {
        // Long enough for AppleScript to call its active procedure several times.
        let runner = AppleScriptRunner()
        let value = try await runner.run(script("""
        set made to {}
        repeat with n from 1 to 6000
        \tset end of made to "item " & n
        end repeat
        return count of made
        """, timeout: 30))
        #expect(value == .integer(6000))
    }

    @Test func scriptsQueuedBehindAStuckOneTimeOutWithoutRunning() async throws {
        let runner = AppleScriptRunner(grace: 0.1)
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-runner-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let slow = script("delay 1.2\nreturn \"late\"", timeout: 0.2)
        let stuck = Task { try await runner.run(slow) }
        try await Task.sleep(for: .milliseconds(50))
        // Queued while the worker is busy; its own deadline passes before the worker is free.
        let queued = script("do shell script \"touch \" & quoted form of \(AppleScriptLiteral.string(marker.path))", timeout: 0.3)
        await #expect(throws: ScriptError.timedOut) { try await runner.run(queued) }
        await #expect(throws: ScriptError.timedOut) { try await stuck.value }
        // Once the worker is free again it serves new requests, and the expired one never ran.
        try await Task.sleep(for: .milliseconds(1300))
        #expect(try await runner.run(script("return \"back\"")) == .text("back"))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func cancellingTheCallerEndsTheWait() async throws {
        let runner = AppleScriptRunner()
        let task = Task { try await runner.run(BrowserScript(label: "slow", source: "delay 2\nreturn 1", timeout: 5)) }
        try await Task.sleep(for: .milliseconds(100))
        let started = Date()
        task.cancel()
        let result = await task.result
        #expect(Date().timeIntervalSince(started) < 1.0)
        #expect(throws: CancellationError.self) { try result.get() }
    }
}
