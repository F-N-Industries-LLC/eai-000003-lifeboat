import Foundation
import LifeboatCore
import LifeboatUI
import Testing

/// What only the built app can show: what its Info.plist declares, what is embedded in it, and
/// how its entry point treats its arguments. The tests read Lifeboat.app where Xcode built it,
/// beside this test bundle.
struct AppBundleTests {
    /// The built Lifeboat.app.
    static let appURL: URL = {
        let testBundle = Bundle(for: Marker.self).bundleURL
        return testBundle.deletingLastPathComponent().appendingPathComponent("Lifeboat.app")
    }()

    let bundle: Bundle

    init() throws {
        bundle = try #require(Bundle(url: Self.appURL), "Lifeboat.app is not at \(Self.appURL.path)")
    }

    @Test func isTheLifeboatApp() {
        #expect(bundle.bundleIdentifier == "app.lifeboat.Lifeboat")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "Lifeboat")
        #expect(bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String == "14.0")
    }

    /// F3 requirement 1: Lifeboat can be chosen as the default browser, which macOS allows only
    /// for an app that declares the http and https schemes.
    @Test func declaresTheWebSchemes() throws {
        let types = try #require(bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(Set(schemes) == ["http", "https", "lifeboat"])
    }

    /// X4: the lifeboat:// scheme is its own URL type, beside the web schemes.
    @Test func declaresTheLifeboatScheme() throws {
        let types = try #require(bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let own = try #require(types.first { ($0["CFBundleURLSchemes"] as? [String]) == ["lifeboat"] })
        #expect(own["CFBundleURLName"] as? String == "Lifeboat links")
    }

    /// X4: the Shortcuts actions "Open in Space" and "Switch Space" are in the app's App Intents
    /// metadata, which is what makes them appear in the Shortcuts app.
    @Test func offersTheShortcutsActions() throws {
        let resources = try #require(bundle.resourceURL)
        let metadata = resources.appendingPathComponent("Metadata.appintents/extract.actionsdata")
        let data = try Data(contentsOf: metadata)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let actions = try #require(json["actions"] as? [String: Any])
        #expect(Set(actions.keys) == ["OpenInSpaceIntent", "SwitchSpaceIntent"])
        let entities = try #require(json["entities"] as? [String: Any])
        #expect(entities.keys.contains("SpaceEntity"))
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

    /// The executable refuses arguments that make no sense, before it shows anything or reads
    /// any data: a snapshot run needs the demo.
    @Test func refusesASnapshotRunOutsideTheDemo() throws {
        let process = Process()
        process.executableURL = try #require(bundle.executableURL)
        process.arguments = ["--snapshot", FileManager.default.temporaryDirectory.appendingPathComponent("never-written").path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 64)
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(message.hasPrefix("Lifeboat: "))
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
        // --only picks scenes, so it needs --snapshot.
        #expect(LaunchOptions(arguments: ["--demo", "--snapshot", "/tmp/p", "--only", "setup-,settings-"]).sceneFilter
                == ["setup-", "settings-"])
        #expect(LaunchOptions(arguments: ["--demo", "--only", "setup-"]).problem != nil)
    }

    /// The update check reads its feed from Info.plist. The shipped placeholder makes no request.
    @Test func declaresTheUpdateFeed() throws {
        let feed = try #require(bundle.object(forInfoDictionaryKey: UpdateChecker.Configuration.infoKey) as? String)
        #expect(!feed.isEmpty)
        let configuration = UpdateChecker.Configuration(bundle: bundle)
        if feed == UpdateChecker.Configuration.placeholder {
            #expect(configuration.feedURL == nil, "the placeholder never reaches the network")
        } else {
            #expect(configuration.feedURL?.scheme == "https")
        }
        #expect(configuration.currentVersion == bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    /// The pairing manifests point at the host inside this bundle.
    @Test func manifestsPointAtTheBundledHost() throws {
        let path = NativeHostInstaller.bundledHostPath(in: bundle)
        #expect(FileManager.default.isExecutableFile(atPath: path))
        let manifest = NativeHostManifest.contents(hostPath: path)
        let object = try #require(try JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        #expect(object["path"] as? String == path)
        #expect(object["name"] as? String == "com.lifeboat.host")
    }

    /// The Safari extension carries the built web extension and the handler, and may reach the
    /// pairing socket from its sandbox.
    @Test func safariExtensionCarriesTheWebExtension() throws {
        let appex = try #require(bundle.builtInPlugInsURL?.appendingPathComponent("Lifeboat Extension.appex"))
        let extensionBundle = try #require(Bundle(url: appex))
        let manifest = try #require(extensionBundle.url(forResource: "manifest", withExtension: "json"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        #expect(object["manifest_version"] as? Int == 3)
        let point = (extensionBundle.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])?["NSExtensionPointIdentifier"] as? String
        #expect(point == "com.apple.Safari.web-extension")
    }
}

/// A class in this test bundle, to find the bundle by.
private final class Marker {}
