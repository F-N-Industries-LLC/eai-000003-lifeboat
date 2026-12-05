import ApplicationServices
import Foundation

/// The system's answer to "may this app send Apple Events to that app?".
public enum AutomationConsent: Equatable, Sendable {
    case granted
    case denied
    /// Not asked yet. Asking will show the system's consent prompt.
    case notDetermined
    /// The system only answers for a running target.
    case targetNotRunning
    /// Any other status code. Treated as "not known yet".
    case unknown(Int)

    /// Maps an `OSStatus` from `AEDeterminePermissionToAutomateTarget`.
    public init(status: Int) {
        switch status {
        case 0: self = .granted
        case AppleEventErrorNumber.notPermitted: self = .denied
        case AppleEventErrorNumber.wouldRequireConsent: self = .notDetermined
        case AppleEventErrorNumber.processNotFound: self = .targetNotRunning
        default: self = .unknown(status)
        }
    }

    /// The driver contract's status for a browser that is installed and running.
    public var accessStatus: AccessStatus {
        switch self {
        case .granted: return .granted
        case .denied: return .denied
        case .notDetermined, .unknown: return .notDetermined
        case .targetNotRunning: return .browserNotRunning
        }
    }
}

/// Reads and requests Automation consent. Behind a protocol so tests never touch the real consent database.
public protocol AutomationPermissionChecking: Sendable {
    /// - Parameter askUserIfNeeded: false reads the current answer and never shows anything. True shows
    ///   the system prompt when the user has not answered yet, and returns once they have.
    func consent(forBundleIdentifier bundleIdentifier: String, askUserIfNeeded: Bool) async -> AutomationConsent
}

/// `AEDeterminePermissionToAutomateTarget`, off the caller's thread.
public struct SystemAutomationPermission: AutomationPermissionChecking {
    /// How long a silent status read may take before it is reported as `.unknown`.
    public var statusTimeout: TimeInterval

    public init(statusTimeout: TimeInterval = 2) {
        self.statusTimeout = statusTimeout
    }

    public func consent(forBundleIdentifier bundleIdentifier: String, askUserIfNeeded: Bool) async -> AutomationConsent {
        if askUserIfNeeded {
            // The prompt stays up until the user answers, which may take minutes: its own thread, no deadline.
            let resumer = OnceResumer<AutomationConsent>()
            Thread.detachNewThread {
                resumer.resume(Self.determine(bundleIdentifier, askUserIfNeeded: true))
            }
            return await withCheckedContinuation { resumer.install($0) }
        }
        let answer = await withDeadline(seconds: statusTimeout) {
            Self.determine(bundleIdentifier, askUserIfNeeded: false)
        }
        return answer ?? .unknown(AppleEventErrorNumber.timeout)
    }

    private static func determine(_ bundleIdentifier: String, askUserIfNeeded: Bool) -> AutomationConsent {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        guard let address = target.aeDesc else { return .unknown(-1) }
        // typeWildCard for both class and id: "any event", which is what the consent prompt covers.
        let wildcard: UInt32 = 0x2A2A_2A2A
        let status = AEDeterminePermissionToAutomateTarget(address, wildcard, wildcard, askUserIfNeeded)
        return AutomationConsent(status: Int(status))
    }
}
