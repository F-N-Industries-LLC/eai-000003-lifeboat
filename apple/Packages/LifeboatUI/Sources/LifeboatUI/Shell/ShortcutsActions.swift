import AppKit
import LifeboatCore

/// What the app's Shortcuts actions do (build document X4: "Open in Space" and "Switch Space").
/// The App Intents themselves live in the app target, where the system finds them; each one only
/// calls in here, and this only calls the model's own Shortcuts functions, which follow the same
/// rules as `lifeboat://` links. An action that arrives while the app is still starting waits for it.
@MainActor
public enum LifeboatShortcutsActions {
    /// The running app's model. Set when the app is ready; demo mode never sets it, so a Shortcut
    /// never acts on the pretend world.
    public private(set) static weak var model: LifeboatModel?
    /// How long an action waits for the app to finish starting.
    public static var startupWait: TimeInterval = 15

    /// An action that could not be carried out, in words for the Shortcuts app to show.
    public struct Failure: LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    public static func attach(_ model: LifeboatModel?) {
        self.model = model
    }

    /// The model, once the app has started.
    static func readyModel() async throws -> LifeboatModel {
        let deadline = Date().addingTimeInterval(startupWait)
        while Date() < deadline {
            if let model { return model }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        if let model { return model }
        throw Failure(message: "Lifeboat is still starting. Try again in a moment.")
    }

    /// Opens an address as a tab in a Space (named, or given by id), in that Space's browser.
    /// Returns a sentence saying where it went.
    @discardableResult
    public static func openInSpace(address: String, space: String) async throws -> String {
        let model = try await readyModel()
        do {
            _ = try await model.openInSpace(address, space: space)
            let name = model.spaces.first { $0.id == space }?.name ?? space
            return "Opened in \(name)."
        } catch let error as LifeboatError {
            throw Failure(message: error.message)
        }
    }

    /// Switches to a Space, named or given by id.
    public static func switchSpace(named space: String) async throws {
        let model = try await readyModel()
        do {
            try await model.switchToSpace(named: space)
        } catch let error as LifeboatError {
            throw Failure(message: error.message)
        }
    }

    /// The Spaces an action can name, in sidebar order, with their ids.
    public static func spaces() async -> [(id: String, name: String)] {
        guard let model = try? await readyModel() else { return [] }
        return model.spaces.map { ($0.id, $0.name) }
    }
}
