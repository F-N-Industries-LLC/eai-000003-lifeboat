import AppKit
import Darwin
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// Constitution principle 11: the sidebar renders in under 100 ms with 500 open tabs, and the Mac
/// app idles under 1 % CPU. The 500-tab draw of the full sidebar and the 50 ms keystroke are in
/// SidebarLayoutTests and AcceptanceF7Tests; these add the icons-only sidebar and idle CPU.
@MainActor
@Suite("Performance", .serialized)
struct PerformanceTests {
    /// CPU time this process has used so far, user and system together.
    static func cpuTime() -> TimeInterval {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> TimeInterval { TimeInterval(time.tv_sec) + TimeInterval(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    @Test("the icons-only sidebar with 500 open tabs draws in under 100 ms")
    func compactFiveHundredTabs() async throws {
        try await withWorld(.snapshot) { world in
            let work = try #require(world.space(named: "Work"))
            let window = try await world.window(of: work)
            for index in 0..<500 {
                _ = world.chrome.simOpenTab(in: window, title: "Report \(index)", url: "https://reports.example/q/\(index)",
                                            activate: false)
            }
            #expect(await world.settle(timeout: 20))
            try world.model.setCompactSidebar(true)
            let state = SidebarViewState(model: world.model)
            let frame = NSRect(x: 0, y: 0, width: CompactSidebarBody.width, height: 760)
            let panel = LifeboatPanel(kind: .sidebar, contentRect: frame)
            var times: [Duration] = []
            for _ in 0..<5 {
                let clock = ContinuousClock()
                times.append(clock.measure {
                    let hosting = PanelHostingView(rootView: SidebarView(state: state, shape: .panel))
                    hosting.frame = frame
                    panel.contentView = hosting
                    hosting.layoutSubtreeIfNeeded()
                    let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                })
            }
            let best = try #require(times.min())
            print("compact sidebar with \(world.model.sidebar.open.count) open tabs: first draw \(times[0]), best \(best)")
            #expect(best < .milliseconds(100), "drawing 500 icons took \(best)")
        }
    }

    /// Demo mode with the sidebar open and nothing happening: the model's own background check,
    /// the pretend browsers being watched and every window following the model, for 10 seconds.
    /// The whole test process must use less than 1 % of one core in that time.
    /// The process's CPU time includes every other test running beside this one, so the figure is
    /// only true when this test runs alone: apple/scripts/test.sh runs it by itself afterwards with
    /// LIFEBOAT_MEASURE_IDLE=1. In the ordinary parallel run it is skipped.
    @Test("idle with the sidebar open, the app uses under 1 % CPU",
          .enabled(if: ProcessInfo.processInfo.environment["LIFEBOAT_MEASURE_IDLE"] == "1"))
    func idleCPU() async throws {
        var options = DemoWorld.Options.demo
        options.showsGuide = false
        try await withStage(options) { stage in
            stage.model.setSidebarVisible(true)
            await stage.settle()
            #expect(stage.controller.sidebar.panel.isVisible)
            // Let everything that follows a change finish before measuring.
            try await Task.sleep(nanoseconds: 1_500_000_000)
            let wall = ContinuousClock()
            let start = Self.cpuTime()
            let began = wall.now
            try await Task.sleep(nanoseconds: 10_000_000_000)
            let used = Self.cpuTime() - start
            let elapsed = wall.now - began
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let percent = used / seconds * 100
            print("idle for \(String(format: "%.1f", seconds)) s with the sidebar open: \(String(format: "%.3f", used)) s of CPU, \(String(format: "%.2f", percent)) %")
            #expect(percent < 1, "idle CPU was \(percent) %")
        }
    }
}
