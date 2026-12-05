import Foundation
import Testing
@testable import BrowserDriverKit

@Suite struct FakeBrowserDriverTests {
    @Test func openStartsBrowserAndActivatesTab() async throws {
        let chrome = FakeBrowserDriver.chrome(running: false)
        #expect(await chrome.isRunning() == false)
        let result = try await chrome.open(OpenRequest(url: URL(string: "https://example.com/a")!))
        #expect(await chrome.isRunning())
        let snapshot = try await chrome.snapshot()
        #expect(snapshot.windows.count == 1)
        #expect(snapshot.tab(result.tab!)?.isActive == true)
    }

    @Test func closingLastTabClosesWindow() async throws {
        let safari = FakeBrowserDriver.safari()
        let window = safari.simOpenWindow(tabs: [("One", "https://one.example/")])
        try await safari.close(tab: window.tabs[0].ref)
        #expect(try await safari.snapshot().windows.isEmpty)
    }

    @Test func deniedAccessThrows() async {
        let chrome = FakeBrowserDriver.chrome(access: .denied)
        await #expect(throws: DriverError.accessDenied) { _ = try await chrome.snapshot() }
    }

    @Test func profileOpensItsOwnWindow() async throws {
        let chrome = FakeBrowserDriver.chrome()
        chrome.simOpenWindow(tabs: [("Home", "https://home.example/")], profile: "Default")
        let result = try await chrome.open(OpenRequest(url: URL(string: "https://work.example/")!, profile: "Profile 1"))
        #expect(chrome.profile(of: result.window!) == "Profile 1")
        #expect(try await chrome.snapshot().windows.count == 2)
    }

    @Test func eventsCarrySnapshots() async throws {
        let chrome = FakeBrowserDriver.chrome()
        let stream = chrome.events()
        let task = Task { () -> BrowserSnapshot? in
            for await event in stream {
                if case .snapshot(let snapshot) = event, !snapshot.windows.isEmpty { return snapshot }
            }
            return nil
        }
        try await Task.sleep(for: .milliseconds(50))
        chrome.simOpenWindow(tabs: [("A", "https://a.example/"), ("B", "https://b.example/")], active: 1)
        let snapshot = await task.value
        #expect(snapshot?.windows.first?.activeTab?.title == "B")
    }
}
