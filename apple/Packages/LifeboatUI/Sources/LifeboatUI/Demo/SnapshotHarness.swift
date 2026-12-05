import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// Light or dark.
public enum SnapshotAppearance: String, CaseIterable, Sendable {
    case light, dark

    var appearance: NSAppearance? {
        NSAppearance(named: self == .light ? .aqua : .darkAqua)
    }
}

/// What a scene asks to have drawn: the app's own windows, as they stand.
public struct SnapshotSubject {
    /// The windows, back to front. One window is drawn alone; several are drawn where they stand
    /// relative to each other, as they are on the screen.
    public var windows: [NSWindow]

    public static func window(_ window: NSWindow) -> SnapshotSubject { SnapshotSubject(windows: [window]) }
    public static func windows(_ windows: [NSWindow]) -> SnapshotSubject { SnapshotSubject(windows: windows) }
}

/// One scripted state of the app.
public struct SnapshotScene: Sendable {
    public var name: String
    /// Options for the world the scene starts from.
    public var options: DemoWorld.Options
    /// Brings the app to the state and says which windows to draw.
    public var prepare: @MainActor @Sendable (SnapshotStage) async throws -> SnapshotSubject

    public init(_ name: String, options: DemoWorld.Options = .snapshot,
                prepare: @escaping @MainActor @Sendable (SnapshotStage) async throws -> SnapshotSubject) {
        self.name = name
        self.options = options
        self.prepare = prepare
    }
}

/// The real app on the demo world, with its real windows, for one scene. The same
/// `AppController` the app runs; only the browsers, the screen size and the clock are pretend.
@MainActor
public final class SnapshotStage {
    public let world: DemoWorld
    public let controller: AppController
    public var model: LifeboatModel { world.model }
    public var sidebar: SidebarViewState { controller.sidebarState }
    public private(set) var demoBrowser: DemoBrowserWindow?

    public init(options: DemoWorld.Options = .snapshot, screens: ScreenGeometry = .fixed()) async throws {
        world = try await DemoWorld.make(options)
        let services = AppServices(model: world.model, follower: world.follower, hotKeys: FakeHotKeyCenter(),
                                   screens: screens, processIdentifier: { DemoWorld.processIdentifier(of: $0) }, demo: world,
                                   system: world.pretendSystem())
        controller = AppController(services: services, options: .windowsOnly)
        controller.start()
        await settle()
    }

    /// Waits until the model has caught up with the pretend browsers and the windows have drawn
    /// what the model now says.
    public func settle() async {
        await world.settle()
        await SnapshotRunner.turnRunLoop(for: 0.12)
    }

    /// Shows the stand-in browser window, for scenes with a docked sidebar.
    public func showDemoBrowser() -> DemoBrowserWindow {
        if let demoBrowser { return demoBrowser }
        let window = DemoBrowserWindow(world: world, screens: controller.services.screens)
        window.show(activating: false)
        demoBrowser = window
        return window
    }

    public func close() async {
        demoBrowser?.close()
        demoBrowser = nil
        await controller.stop()
    }
}

/// Draws the app's real windows to PNG files. Nothing is mocked up: a scene drives the model and
/// the view state as a user would, and the picture is what the window's own views draw.
///
/// The pictures are drawn by the views into a bitmap at twice the point size. That needs no
/// Screen Recording permission and gives the same pixels whatever display the Mac has.
@MainActor
public enum SnapshotRunner {
    public enum Failure: Error, CustomStringConvertible {
        case nothingToDraw(scene: String)
        case cannotEncode(scene: String)

        public var description: String {
            switch self {
            case .nothingToDraw(let scene): return "The scene “\(scene)” has no window to draw."
            case .cannotEncode(let scene): return "The picture of “\(scene)” could not be written as PNG."
            }
        }
    }

    /// The scale every picture is drawn at.
    public static let scale: CGFloat = 2

    /// Runs every scene in light and in dark and writes `<scene>-light.png` and `<scene>-dark.png`,
    /// and `manifest.json` describing each picture in one line. Returns the pictures written, in order.
    @discardableResult
    public static func run(into directory: URL, scenes: [SnapshotScene] = SnapshotScenes.all,
                           appearances: [SnapshotAppearance] = SnapshotAppearance.allCases) async throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var written: [URL] = []
        for scene in scenes {
            let stage = try await SnapshotStage(options: scene.options)
            do {
                let subject = try await scene.prepare(stage)
                await stage.settle()
                for appearance in appearances {
                    let image = try await render(subject, appearance: appearance, scene: scene.name)
                    let url = directory.appendingPathComponent("\(scene.name)-\(appearance.rawValue).png")
                    guard let data = image.representation(using: .png, properties: [:]) else {
                        throw Failure.cannotEncode(scene: scene.name)
                    }
                    try data.write(to: url, options: .atomic)
                    written.append(url)
                }
            } catch {
                await stage.close()
                throw error
            }
            await stage.close()
        }
        // One line per picture, for whoever uses them (marketing/captures/mac/manifest.json).
        try SnapshotScenes.manifest(for: scenes, appearances: appearances)
            .write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        return written
    }

    /// Draws the subject's windows in one appearance.
    public static func render(_ subject: SnapshotSubject, appearance: SnapshotAppearance,
                              scene: String = "") async throws -> NSBitmapImageRep {
        let windows = subject.windows.filter { $0.contentView != nil }
        guard !windows.isEmpty else { throw Failure.nothingToDraw(scene: scene) }
        for window in windows {
            window.appearance = appearance.appearance
            window.contentView?.needsLayout = true
            window.contentView?.needsDisplay = true
        }
        await turnRunLoop(for: 0.25)
        let pictures = windows.map { (frame: $0.frame, rep: draw($0)) }
        if pictures.count == 1 { return pictures[0].rep }

        // Several windows: each is drawn where it stands relative to the others.
        let bounds = pictures.map(\.frame).reduce(pictures[0].frame) { $0.union($1) }
        let canvas = bitmap(size: bounds.size)
        guard let context = NSGraphicsContext(bitmapImageRep: canvas) else { throw Failure.cannotEncode(scene: scene) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for picture in pictures {
            let origin = NSPoint(x: picture.frame.minX - bounds.minX, y: picture.frame.minY - bounds.minY)
            picture.rep.draw(in: NSRect(origin: origin, size: picture.frame.size), from: .zero, operation: .sourceOver,
                             fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        return canvas
    }

    /// One window, drawn by its own views. A window with a title bar is drawn with it.
    public static func draw(_ window: NSWindow) -> NSBitmapImageRep {
        let content = window.contentView!
        let view = window.styleMask.contains(.titled) ? (content.superview ?? content) : content
        view.layoutSubtreeIfNeeded()
        let rep = bitmap(size: view.bounds.size)
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// An empty bitmap of a size in points, with `scale` pixels to the point.
    static func bitmap(size: NSSize) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()),
                                   pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        return rep
    }

    /// Lets the main run loop turn, so that SwiftUI lays out, finishes its transitions and draws.
    public static func turnRunLoop(for seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 15_000_000)
            CATransaction.flush()
        }
    }
}
