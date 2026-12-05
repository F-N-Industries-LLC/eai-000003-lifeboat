import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// The starting point most section X tests share: Work on Chrome with three tabs (the first
/// showing), Home on Safari with one, Chrome in front and Work active.
@MainActor
struct TwoSpaces {
    let harness: Harness
    let work: Space
    let home: Space
    let workWindow: WindowSnapshot
    let homeWindow: WindowSnapshot

    var model: LifeboatModel { harness.model }

    static func make(_ harness: Harness? = nil) async throws -> TwoSpaces {
        let harness = try harness ?? Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let home = try harness.model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.connectBoth()
        let workWindow = harness.chrome.simOpenWindow(tabs: [
            ("Inbox", "https://mail.example.com/inbox"),
            ("Q3 budget", "https://docs.example.com/spreadsheets/q3"),
            ("Board", "https://tracker.example.com/board"),
        ], active: 0)
        let homeWindow = harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/")])
        await harness.settle()
        try await harness.model.activateSpace(work.id)
        harness.model.session.noteFrontmostBrowser(.chrome)
        await harness.settle()
        return TwoSpaces(harness: harness, work: work, home: home, workWindow: workWindow, homeWindow: homeWindow)
    }

    /// The live tab Lifeboat knows for a tab the fake browser opened.
    func ref(_ title: String) throws -> TabRef {
        try unwrap(harness.session.allTabs.first { $0.title == title }?.ref, "the tab \(title)")
    }

    func opens(_ driver: FakeBrowserDriver) -> [OpenRequest] {
        driver.calls.compactMap { if case .open(let request) = $0 { return request } else { return nil } }
    }
}
