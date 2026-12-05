import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Fixes from the review of the model's timing and paths.
@MainActor
@Suite("Review fixes: model")
struct ReviewModelFixesTests {
    // MARK: Finding 7: hand-off tabs close when their minute is up

    @Test("X9 item 5: a hand-off tab is archived and closed when its minute is up, with no housekeeping round in between")
    func handOffTabClosesOnTime() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let clock = setup.harness.clock
        try model.setCloseHandOffTabs(true)
        // Housekeeping is running, but its next round is an hour away.
        model.startHousekeeping(every: 3600)
        defer { model.stopHousekeeping() }
        let zoom = try unwrap(setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Join", url: "https://zoom.us/j/987",
                                                              activate: false))
        await setup.harness.settle()
        #expect(model.handOffTabs.map(\.ref) == [zoom])

        // Fifty-nine seconds on, nothing closes.
        clock.advance(59)
        try await Task.sleep(for: .milliseconds(1300))
        #expect(model.session.tab(zoom) != nil)

        // At sixty it goes, within the timer's next look at the clock.
        clock.advance(1)
        #expect(await eventually(timeout: 3) { model.session.tab(zoom) == nil })
        await setup.harness.settle()
        #expect(await setup.harness.entries().map(\.url) == ["https://zoom.us/j/987"])
        #expect(model.handOffTabs.isEmpty)
        #expect(model.handOffTimer == nil)
    }

    @Test("X9 item 5: the timer runs only while housekeeping does, and a pinned hand-off tab sets no deadline")
    func handOffTimerScope() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        try model.setCloseHandOffTabs(true)
        let zoom = try unwrap(setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Join", url: "https://zoom.us/j/1",
                                                              activate: false))
        await setup.harness.settle()
        #expect(model.handOffTimer == nil)
        model.startHousekeeping(every: 3600)
        #expect(model.handOffTimer != nil)
        model.stopHousekeeping()
        #expect(model.handOffTimer == nil)

        // Pinned, the tab is never closed this way, so nothing waits for it.
        _ = try model.pinTab(zoom)
        model.startHousekeeping(every: 3600)
        defer { model.stopHousekeeping() }
        model.refresh()
        #expect(model.handOffTimer == nil)
    }
}
