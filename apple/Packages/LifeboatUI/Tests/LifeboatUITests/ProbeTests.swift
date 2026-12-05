import AppKit
import ApplicationServices
import Testing
@testable import LifeboatUI

@Suite("Probe") @MainActor
struct ProbeTests {
    @Test func probe() async throws {
        try await withStage { stage in
            let panel = stage.controller.sidebar.panel
            let pid = ProcessInfo.processInfo.processIdentifier
            let done = Task.detached { () -> Int32 in
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 3)
                var value: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
                return error.rawValue
            }
            for _ in 0..<40 { await SnapshotRunner.turnRunLoop(for: 0.1) ; if done.isCancelled { break } }
            let code = await done.value
            print("PROBE ax error", code)
            await SnapshotRunner.turnRunLoop(for: 0.3)
            let spoken = spokenText(in: panel)
            print("PROBE count", spoken.count)
            for s in spoken.prefix(40) { print("PROBE:", s) }
        }
    }
}
