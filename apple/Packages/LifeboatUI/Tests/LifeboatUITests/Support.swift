import AppKit
import BrowserDriverKit
import BrowserDrivers
import Foundation
import Vision
import LifeboatCore
@testable import LifeboatUI

/// Runs `body` on a pretend world and takes the world down afterwards, whatever happened.
@MainActor
func withWorld(_ options: DemoWorld.Options = .bare, _ body: @MainActor (DemoWorld) async throws -> Void) async throws {
    _ = NSApplication.shared
    let world = try await DemoWorld.make(options)
    do {
        try await body(world)
    } catch {
        await world.tearDown()
        throw error
    }
    await world.tearDown()
}

/// Runs `body` on the real app (its windows, hot keys and menus) standing on a pretend world.
@MainActor
func withStage(_ options: DemoWorld.Options = .snapshot, _ body: @MainActor (SnapshotStage) async throws -> Void) async throws {
    _ = NSApplication.shared
    let stage = try await SnapshotStage(options: options)
    do {
        try await body(stage)
    } catch {
        await stage.close()
        throw error
    }
    await stage.close()
}

@MainActor
extension DemoWorld {
    /// The window of the pretend browser that shows a Space, opened if need be.
    func window(of space: Space) async throws -> BrowserDriverKit.WindowRef {
        if let window = model.session.window(for: space) { return window }
        try await model.activateSpace(space.id)
        await settle()
        if let window = model.session.window(for: space) { return window }
        // A Space with no tab has no window yet: opening one page gives it one.
        _ = try await openTab("Start", "https://start.example/", in: space.id)
        await settle()
        guard let window = model.session.window(for: space) else { throw TestFailure("no window for \(space.name)") }
        return window
    }

    /// The open-tab rows of the sidebar, by title.
    var openTitles: [String] { model.sidebar.open.map(\.title) }

    func pinnedItem(_ title: String) -> SidebarItemRow? {
        for node in model.sidebar.flattenedPinned {
            if case .item(let row) = node, row.title == title { return row }
        }
        return nil
    }

    /// A pinned item's row by its id. An item's row shows the page title last seen unless the
    /// user named it, so rows are found by id once their tab has opened.
    func pinnedItem(id: ItemID) -> SidebarItemRow? {
        for node in model.sidebar.flattenedPinned {
            if case .item(let row) = node, row.id == id { return row }
        }
        return nil
    }

    func folder(_ title: String) -> SidebarFolderRow? {
        for node in model.sidebar.flattenedPinned {
            if case .folder(let row) = node, row.title == title { return row }
        }
        return nil
    }

    func openRow(_ title: String) -> SidebarTabRow? {
        model.sidebar.open.first { $0.title == title }
    }
}

struct TestFailure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// Waits until `condition` holds, for views and window controllers that follow the model a turn
/// of the run loop later.
@MainActor
func eventually(timeout: TimeInterval = 3, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

// MARK: - Reading what a window shows

/// The text a window shows, read off its own drawing. SwiftUI builds its accessibility tree only
/// for an outside assistive client, which a test process cannot be (no Accessibility consent can
/// be given here), so the tests read the real pixels instead: the window is drawn exactly as the
/// snapshot harness draws it, at twice the point size, and the words are recognised by Vision.
/// Each entry is one line of text as it appears, top to bottom.
@MainActor
func spokenText(in window: NSWindow) -> [String] {
    guard window.contentView != nil else { return [] }
    window.contentView?.layoutSubtreeIfNeeded()
    let rep = SnapshotRunner.draw(window)
    guard let image = rep.cgImage else { return [] }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.minimumTextHeight = 0
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do { try handler.perform([request]) } catch { return [] }
    let lines = (request.results ?? [])
        .sorted { ($0.boundingBox.maxY, -$0.boundingBox.minX) > ($1.boundingBox.maxY, -$1.boundingBox.minX) }
        .compactMap { $0.topCandidates(1).first?.string }
    return lines
}

/// Whether the window shows `text`, ignoring case, curly quotes and spacing differences that
/// text recognition introduces.
@MainActor
func speaks(_ window: NSWindow, _ text: String) -> Bool {
    let wanted = normalisedForReading(text)
    let shown = spokenText(in: window).map(normalisedForReading)
    return shown.contains { $0.contains(wanted) } || normalisedForReading(shown.joined(separator: " ")).contains(wanted)
}

/// Whether one line of what the window shows is exactly `text` (a label on its own, such as
/// "Profile"), ignoring case.
@MainActor
func showsLine(_ window: NSWindow, _ text: String) -> Bool {
    let wanted = normalisedForReading(text)
    return spokenText(in: window).contains { normalisedForReading($0) == wanted }
}

func normalisedForReading(_ text: String) -> String {
    var result = text.lowercased()
    for (from, to) in [("“", "\""), ("”", "\""), ("‘", "'"), ("’", "'"), ("…", "..."), ("\u{2009}", " "), ("\u{00A0}", " ")] {
        result = result.replacingOccurrences(of: from, with: to)
    }
    return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}
