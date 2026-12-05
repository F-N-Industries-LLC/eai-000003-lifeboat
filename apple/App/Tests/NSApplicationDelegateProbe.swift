import AppKit

/// The running app's delegate, read on the main actor.
@MainActor
enum NSApplicationDelegateProbe {
    static var delegate: (any NSApplicationDelegate)? { NSApp?.delegate }
}
