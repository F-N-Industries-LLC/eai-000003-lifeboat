import Foundation

/// The Apple Event and AppleScript error numbers the drivers know how to explain.
public enum AppleEventErrorNumber {
    /// errAEEventNotPermitted: the user refused Automation access for this browser.
    public static let notPermitted = -1743
    /// errAEEventWouldRequireUserConsent: access has not been asked for yet.
    public static let wouldRequireConsent = -1744
    /// procNotFound: the browser is not running.
    public static let processNotFound = -600
    /// connectionInvalid: the browser went away while the event was on its way.
    public static let connectionInvalid = -609
    /// errAETimeout: no reply in time.
    public static let timeout = -1712
    /// errAEWaitCanceled: the wait for a reply was abandoned.
    public static let waitCancelled = -1711
    /// errAENoSuchObject: the window or tab is not there (any more).
    public static let noSuchObject = -1728
    /// errAEIllegalIndex: an index beyond the last window or tab.
    public static let illegalIndex = -1719
    /// errAEEventNotHandled: the browser does not answer this event at all.
    public static let eventNotHandled = -1708
    /// errAEHandlerNotFound.
    public static let handlerNotFound = -1717
    /// kLSApplicationNotFoundErr: no application with that bundle identifier.
    public static let applicationNotFound = -10814
    /// userCanceledErr.
    public static let userCancelled = -128
}

/// What kind of thing a script was addressing, so "no such object" can be reported precisely.
public enum ScriptTarget: Sendable {
    case browser
    case window
    case tab
}

extension DriverError {
    /// Maps a script failure onto the driver contract's errors.
    ///
    /// | Number | Meaning | Result |
    /// | --- | --- | --- |
    /// | -1743 | Automation access refused | `.accessDenied` |
    /// | -1744 | Automation access not asked yet | `.accessNotDetermined` |
    /// | -600, -609 | Browser not running, or it quit mid-request | `.notRunning` |
    /// | -1712, -1711 | No reply in time | `.timedOut` |
    /// | -10814 | Browser not on this Mac | `.notInstalled` |
    /// | -1728, -1719 | Window or tab gone | `.windowNotFound` / `.tabNotFound` by `target`, else `.failed` |
    /// | -1708, -1717 | Browser does not handle the event | `.unsupported("Apple Events")` |
    /// | anything else | | `.failed(message and number)` |
    public init(scriptError: ScriptError, target: ScriptTarget = .browser) {
        switch scriptError.number {
        case AppleEventErrorNumber.notPermitted:
            self = .accessDenied
        case AppleEventErrorNumber.wouldRequireConsent:
            self = .accessNotDetermined
        case AppleEventErrorNumber.processNotFound, AppleEventErrorNumber.connectionInvalid:
            self = .notRunning
        case AppleEventErrorNumber.timeout, AppleEventErrorNumber.waitCancelled:
            self = .timedOut
        case AppleEventErrorNumber.applicationNotFound:
            self = .notInstalled
        case AppleEventErrorNumber.noSuchObject, AppleEventErrorNumber.illegalIndex:
            switch target {
            case .tab: self = .tabNotFound
            case .window: self = .windowNotFound
            case .browser: self = .failed(scriptError.description)
            }
        case AppleEventErrorNumber.eventNotHandled, AppleEventErrorNumber.handlerNotFound:
            self = .unsupported("Apple Events")
        default:
            self = .failed(scriptError.description)
        }
    }

    /// Any error thrown while talking to a browser, as a `DriverError`.
    public init(underlying error: any Error, target: ScriptTarget = .browser) {
        if let driverError = error as? DriverError {
            self = driverError
        } else if let scriptError = error as? ScriptError {
            self.init(scriptError: scriptError, target: target)
        } else if error is CancellationError {
            self = .failed("Cancelled.")
        } else {
            self = .failed(String(describing: error))
        }
    }
}
