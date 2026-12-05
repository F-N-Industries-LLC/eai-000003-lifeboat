import Foundation
import LifeboatCore

@MainActor
public extension DemoWorld {
    /// The system around the windows, pretend: nothing on the Mac changes. Pages and Finder
    /// reveals go to `openedSystemURLs`, the pairing manifests go into a home folder inside the
    /// demo's own temporary folder, and there is no update check.
    func pretendSystem(files: any FileChoosing = FakeFileChooser(), loginItem: FakeLoginItem = FakeLoginItem(),
                       accessibility: FakeAccessibilityTrust = FakeAccessibilityTrust(),
                       keyTaps: FakeKeyTaps = FakeKeyTaps()) -> SystemServices {
        let home = directory.appendingPathComponent("Home", isDirectory: true)
        // The pretend Chrome has been used in this pretend home, and the pretend app carries its
        // pairing helper, so the pairing files can be written here.
        try? FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Application Support/Google/Chrome"),
                                                 withIntermediateDirectories: true)
        let host = home.appendingPathComponent("Lifeboat.app/Contents/MacOS/lifeboat-host")
        try? FileManager.default.createDirectory(at: host.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: host.path) {
            FileManager.default.createFile(atPath: host.path, contents: Data("#!/bin/sh\nexit 0\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
        }
        return .pretend(home: home, store: model.store, log: openedSystemURLs, files: files, loginItem: loginItem,
                        accessibility: accessibility, keyTaps: keyTaps)
    }
}
