import Foundation
import LifeboatCore
import LifeboatUI
import Testing

/// What only the built app can show: what its Info.plist declares, what is embedded in it, and
/// that the entry point stays out of the way while tests run inside it.
@MainActor
struct AppBundleTests {
    let bundle = Bundle.main

    @Test func theTestsRunInsideTheApp() {
        #expect(bundle.bundleIdentifier == "app.lifeboat.Lifeboat")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "Lifeboat")
    }

    /// F3 requirement 1: Lifeboat can be chosen as the default browser, which macOS allows only
    /// for an app that declares the http and https schemes.
    @Test func declaresTheWebSchemes() throws {
        let types = try #require(bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(Set(schemes) == ["http", "https"])
    }

    @Test func saysWhatAppleEventsAreFor() throws {
        let text = try #require(bundle.object(forInfoDictionaryKey: "NSAppleEventsUsageDescription") as? String)
        #expect(text.contains("never reads page content"))
    }

    @Test func declaresTheBackupFileType() throws {
        let exported = try #require(bundle.object(forInfoDictionaryKey: "UTExportedTypeDeclarations") as? [[String: Any]])
        #expect(exported.contains { $0["UTTypeIdentifier"] as? String == "app.lifeboat.backup" })
    }

    /// The native-messaging host sits beside the app's executable, where the manifests point.
    @Test func embedsTheNativeMessagingHost() throws {
        let executable = try #require(bundle.executableURL)
        let host = executable.deletingLastPathComponent().appendingPathComponent("lifeboat-host")
        #expect(FileManager.default.isExecutableFile(atPath: host.path))
    }

    @Test func embedsTheSafariExtension() throws {
        let plugIns = try #require(bundle.builtInPlugInsURL)
        let appex = plugIns.appendingPathComponent("Lifeboat Extension.appex")
        #expect(FileManager.default.fileExists(atPath: appex.path))
        let info = try #require(Bundle(url: appex)?.bundleIdentifier)
        #expect(info == "app.lifeboat.Lifeboat.Extension")
    }

    @Test func hasItsIcon() throws {
        let name = try #require(bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String)
        #expect(bundle.url(forResource: name, withExtension: "icns") != nil)
    }

    /// A test run inside the app starts no model, registers no hot key and takes no link.
    @Test func theAppStaysInertWhileHostingTests() throws {
        #expect(LifeboatAppDelegate.isHostingTests)
        let delegate = try #require(NSApplicationDelegateProbe.delegate as? LifeboatAppDelegate)
        #expect(delegate.controller == nil)
    }

    @Test func launchArgumentsAreUnderstood() {
        #expect(LaunchOptions(arguments: []).isDemo == false)
        #expect(LaunchOptions(arguments: ["--demo"]).isDemo)
        let snapshot = LaunchOptions(arguments: ["--demo", "--snapshot", "/tmp/pictures"])
        #expect(snapshot.snapshotDirectory?.path == "/tmp/pictures")
        #expect(snapshot.problem == nil)
        #expect(LaunchOptions(arguments: ["--snapshot", "/tmp/pictures"]).problem != nil)
        #expect(LaunchOptions(arguments: ["--demo", "--snapshot"]).problem != nil)
        // Arguments macOS and Xcode add are not Lifeboat's to reject.
        #expect(LaunchOptions(arguments: ["-NSDocumentRevisionsDebugMode", "YES"]).problem == nil)
    }
}
