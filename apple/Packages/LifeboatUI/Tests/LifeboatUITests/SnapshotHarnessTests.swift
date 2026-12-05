import AppKit
import Foundation
import Testing
@testable import LifeboatUI

@Suite("Snapshot harness")
@MainActor
struct SnapshotHarnessTests {
    @Test("scene names are unique, lower case with hyphens, and cover the sidebar, command bar, archive and panels")
    func scenes() {
        let names = SnapshotScenes.all.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil })
        for prefix in ["sidebar", "command-bar", "archive", "space-editor"] {
            #expect(names.contains { $0.hasPrefix(prefix) })
        }
        #expect(names.count >= 25)
    }

    /// The marketing captures (marketing/captures/mac) come from one run; each picture needs its line.
    @Test("every scene has a one-line description, and the headline features each have a scene")
    func everySceneIsDescribed() throws {
        let names = SnapshotScenes.all.map(\.name)
        for name in names {
            let description = try #require(SnapshotScenes.descriptions[name], "\(name) has no description")
            #expect(!description.contains("\n") && description.count < 200)
        }
        #expect(Set(SnapshotScenes.descriptions.keys) == Set(names), "no description for a scene that does not exist")
        for headline in ["sidebar-work", "sidebar-personal", "command-bar-search", "archive", "mini-window-bar", "settings-routing",
                         "import-arc-preview", "setup-browsers", "settings-general", "recent-tabs", "sidebar-compact",
                         "sidebar-folder-preview", "sidebar-docked"] {
            #expect(names.contains(headline), "\(headline)")
        }
        let manifest = SnapshotScenes.manifest(for: Array(SnapshotScenes.all.prefix(2)), appearances: SnapshotAppearance.allCases)
        let json = try #require(try JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        let captures = try #require(json["captures"] as? [[String: String]])
        #expect(captures.count == 4)
        #expect(captures[0]["file"] == "\(names[0])-light.png")
        #expect(json["scale"] as? Int == 2)
    }

    @Test("a scene is drawn by the app's real windows, as PNG at twice the point size, in light and in dark")
    func draws() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-snapshots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let wanted = ["sidebar-work", "command-bar-search", "archive"]
        let scenes = SnapshotScenes.all.filter { wanted.contains($0.name) }
        #expect(scenes.count == wanted.count)

        let written = try await SnapshotRunner.run(into: directory, scenes: scenes)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("manifest.json").path))
        #expect(written.map(\.lastPathComponent) == [
            "sidebar-work-light.png", "sidebar-work-dark.png", "command-bar-search-light.png", "command-bar-search-dark.png",
            "archive-light.png", "archive-dark.png",
        ])

        func picture(_ name: String) throws -> NSBitmapImageRep {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            #expect(data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), "\(name) is a PNG")
            return try #require(NSBitmapImageRep(data: data))
        }
        /// How bright the picture is on average, from 0 to 1, over a grid of samples.
        func brightness(_ rep: NSBitmapImageRep) -> Double {
            var sum = 0.0
            var count = 0.0
            for x in stride(from: 10, to: rep.pixelsWide - 10, by: max(1, rep.pixelsWide / 24)) {
                for y in stride(from: 10, to: rep.pixelsHigh - 10, by: max(1, rep.pixelsHigh / 24)) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { continue }
                    sum += Double(color.redComponent + color.greenComponent + color.blueComponent) / 3
                    count += 1
                }
            }
            return count > 0 ? sum / count : 0
        }

        // The sidebar: 260 by 760 points, so 520 by 1520 pixels.
        let light = try picture("sidebar-work-light.png")
        let dark = try picture("sidebar-work-dark.png")
        #expect(light.pixelsWide == 520 && light.pixelsHigh == 1520)
        #expect(dark.pixelsWide == 520 && dark.pixelsHigh == 1520)
        #expect(brightness(light) > 0.75, "the light picture is light")
        #expect(brightness(dark) < 0.3, "the dark picture is dark")
        // Not a blank rectangle: the rows make the picture vary.
        var colours = Set<String>()
        for y in stride(from: 20, to: light.pixelsHigh - 20, by: 9) {
            if let color = light.colorAt(x: 110, y: y)?.usingColorSpace(.sRGB) {
                colours.insert("\(Int(color.redComponent * 20))-\(Int(color.greenComponent * 20))-\(Int(color.blueComponent * 20))")
            }
        }
        #expect(colours.count >= 4, "the sidebar picture has content")
        // The panel's corners are round: its very corner is clear.
        #expect((light.colorAt(x: 0, y: 0)?.alphaComponent ?? 1) < 0.1)

        // The command bar is 680 points wide.
        let bar = try picture("command-bar-search-light.png")
        #expect(bar.pixelsWide == 1360)
        #expect(bar.pixelsHigh > 400)
        // The archive window is drawn with its title bar.
        let archive = try picture("archive-dark.png")
        #expect(archive.pixelsWide == 1520)
        #expect(archive.pixelsHigh > 1120 - 2)
        #expect(brightness(archive) < 0.3)
    }

    @Test("drawing happens at the same size whatever the display, because nothing is captured from the screen")
    func bitmapScale() {
        let rep = SnapshotRunner.bitmap(size: NSSize(width: 260, height: 100))
        #expect(rep.pixelsWide == 520 && rep.pixelsHigh == 200)
        #expect(rep.size == NSSize(width: 260, height: 100))
        #expect(SnapshotRunner.scale == 2)
    }
}
