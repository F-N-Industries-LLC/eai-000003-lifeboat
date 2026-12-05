import Foundation

// Every Apple Event Lifeboat sends to a browser is written as AppleScript text and handed to a
// `ScriptRunner`. The real runner executes it; tests hand the drivers a runner with canned replies,
// so parsing, id derivation, private-window filtering and error mapping never need a real browser.

/// What a script returned, reduced to the handful of shapes the drivers read.
///
/// A script returns one value for a whole request (for a snapshot: one nested list holding every
/// window and tab), so a request costs one script execution however many tabs are open. The reply
/// stays structured instead of being joined into delimited text, because a page title may contain
/// any character and must never be able to shift a field boundary.
public indirect enum ScriptValue: Equatable, Sendable {
    /// AppleScript's `missing value`, or no result at all.
    case null
    case bool(Bool)
    case integer(Int)
    case real(Double)
    case text(String)
    case list([ScriptValue])

    public var listValue: [ScriptValue]? {
        if case .list(let items) = self { return items }
        return nil
    }

    /// Text as it is, or a number written out. Chromium ids are text in current builds and were
    /// integers in old ones; both read the same through this.
    public var textValue: String? {
        switch self {
        case .text(let value): return value
        case .integer(let value): return String(value)
        case .real(let value):
            if value == value.rounded(), abs(value) < 1e15 { return String(Int(value)) }
            return String(value)
        default: return nil
        }
    }

    public var intValue: Int? {
        switch self {
        case .integer(let value): return value
        case .real(let value):
            guard value.isFinite, abs(value) < 1e15 else { return nil }
            return Int(value.rounded())
        case .text(let value): return Int(value.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .integer(let value): return Double(value)
        case .real(let value): return value.isFinite ? value : nil
        case .text(let value): return Double(value.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let value): return value
        case .integer(let value): return value != 0
        case .text(let value):
            switch value.lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        default: return nil
        }
    }
}

extension ScriptValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int) { self = .integer(value) }
    public init(floatLiteral value: Double) { self = .real(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: ScriptValue...) { self = .list(elements) }
    public init(nilLiteral: ()) { self = .null }
}

/// One piece of AppleScript to run against one browser.
public struct BrowserScript: Equatable, Sendable {
    /// Short name of the request ("chromium.snapshot", "safari.closeTab", ...), for tests and logs.
    public var label: String
    public var source: String
    /// Longest the caller will wait, in seconds. The same number is written into the script's own
    /// `with timeout` clause, so a browser that stops answering frees the worker thread as well.
    public var timeout: TimeInterval
    /// True when the text never changes between calls, so its compiled form is worth keeping.
    public var isReusable: Bool

    public init(label: String, source: String, timeout: TimeInterval, isReusable: Bool = false) {
        self.label = label
        self.source = source
        self.timeout = timeout
        self.isReusable = isReusable
    }
}

/// A script failed. `number` is the Apple Event or AppleScript error number (for example -1743).
public struct ScriptError: Error, Equatable, Sendable, CustomStringConvertible {
    public var number: Int
    public var message: String

    public init(number: Int, message: String = "") {
        self.number = number
        self.message = message
    }

    public var description: String { message.isEmpty ? "error \(number)" : "\(message) (\(number))" }

    /// The reply did not arrive in time (errAETimeout).
    public static let timedOut = ScriptError(number: -1712, message: "The browser did not answer in time.")
}

/// Executes scripts. Throws `ScriptError`; never blocks its caller for longer than the script's timeout
/// plus a short grace period.
public protocol ScriptRunner: Sendable {
    func run(_ script: BrowserScript) async throws -> ScriptValue
}

/// Writing values into AppleScript text.
public enum AppleScriptLiteral {
    /// A quoted AppleScript string. Only the backslash and the double quote are special inside one;
    /// control characters are dropped so a value can never end the line it is written on.
    public static func string(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0x2028 || scalar.value == 0x2029 {
                    continue
                }
                out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// `{l, t, r, b}`: the rectangle form both scripting dictionaries use for window bounds.
    public static func bounds(_ frame: WindowFrame) -> String {
        let left = whole(frame.x)
        let top = whole(frame.y)
        let right = left + max(1, whole(frame.width))
        let bottom = top + max(1, whole(frame.height))
        return "{\(left), \(top), \(right), \(bottom)}"
    }

    /// A screen coordinate as a whole number. Anything that is not a number, or is far outside any
    /// arrangement of displays, is pulled back into range instead of trapping.
    static func whole(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(100_000, max(-100_000, value)).rounded())
    }

    /// Whole seconds for a `with timeout` clause, at least 1.
    public static func timeoutSeconds(_ timeout: TimeInterval) -> Int {
        max(1, Int(timeout.rounded(.up)))
    }
}
