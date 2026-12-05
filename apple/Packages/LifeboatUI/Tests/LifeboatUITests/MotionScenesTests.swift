import AppKit
import Foundation
import Testing
@testable import LifeboatUI

@Suite("Motion sequences for the videos")
@MainActor
struct MotionScenesTests {
    @Test("motion frames are named motion-<sequence>-NN, are unique, and stay out of the default scenes")
    func names() {
        let names = SnapshotScenes.motion.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0.range(of: "^motion-[a-z0-9-]+-[0-9]{2}$", options: .regularExpression) != nil })
        let defaults = Set(SnapshotScenes.all.map(\.name))
        #expect(names.allSatisfy { !defaults.contains($0) })
        for sequence in ["command-q3", "spaces", "arc-import", "clear", "auto-archive", "archive-search", "compact", "mini-window"] {
            #expect(names.contains("motion-\(sequence)-01"), "\(sequence)")
        }
    }

    @Test("a typing sequence draws the command bar one keystroke at a time")
    func typing() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-motion-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scenes = SnapshotScenes.motion.filter { $0.name.hasPrefix("motion-command-q3-") }
        #expect(scenes.count == "q3 bud".count + 1)
        let written = try await SnapshotRunner.run(into: directory, scenes: Array(scenes.prefix(2)), appearances: [.light])
        #expect(written.map(\.lastPathComponent) == ["motion-command-q3-01-light.png", "motion-command-q3-02-light.png"])
    }
}
