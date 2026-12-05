import AppKit
import BrowserDriverKit
import BrowserDrivers
import Foundation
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

// MARK: - Reading a window the way VoiceOver does

/// Everything a window says to assistive technology: the labels, titles and values of every
/// element in it, in order. This is how the tests read the real views without a screen.
@MainActor
func spokenText(in window: NSWindow) -> [String] {
    guard let root = window.contentView else { return [] }
    root.layoutSubtreeIfNeeded()
    var result: [String] = []
    var seen = 0
    func visit(_ element: Any, depth: Int) {
        guard depth < 40, seen < 5_000 else { return }
        seen += 1
        guard let object = element as? NSObject else { return }
        if let accessible = object as? NSAccessibilityProtocol {
            for text in [accessible.accessibilityLabel(), accessible.accessibilityTitle(), accessible.accessibilityValue() as? String] {
                if let text, !text.isEmpty, result.last != text { result.append(text) }
            }
            for child in accessible.accessibilityChildren() ?? [] { visit(child, depth: depth + 1) }
        }
    }
    visit(root, depth: 0)
    return result
}

@MainActor
func speaks(_ window: NSWindow, _ text: String) -> Bool {
    spokenText(in: window).contains { $0.localizedCaseInsensitiveContains(text) }
}
