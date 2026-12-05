import Foundation

/// Times in the data file: ISO 8601 in UTC with a trailing `Z`. Readers accept fractional seconds
/// and offsets; the writer adds fractional seconds only when the time has any.
public enum LifeboatTime {
    private static let plain = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public static func parse(_ string: String) -> Date? {
        if let date = try? plain.parse(string) { return date }
        if let date = try? fractional.parse(string) { return date }
        return parseLongFraction(string)
    }

    /// More than three fractional digits ("…05.123456Z") is valid ISO 8601 that the system parser refuses.
    private static func parseLongFraction(_ string: String) -> Date? {
        guard let dot = string.firstIndex(of: ".") else { return nil }
        let afterDot = string[string.index(after: dot)...]
        let digits = afterDot.prefix(while: \.isNumber)
        guard digits.count > 3 else { return nil }
        let rest = afterDot.dropFirst(digits.count)
        return try? fractional.parse(String(string[..<dot]) + "." + digits.prefix(3) + rest)
    }

    /// Whole milliseconds, rounded to the nearest. The system formatter truncates, and a time read
    /// back from ".441Z" is a hair under it as a binary fraction, so formatting the date itself wrote
    /// ".440Z": every read and write moved a time one millisecond earlier, and the other products'
    /// copies of a record no longer had the same `updatedAt` (found by shared/integration).
    public static func format(_ date: Date) -> String {
        let milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
        var seconds = milliseconds / 1000
        var fraction = milliseconds % 1000
        if fraction < 0 {
            seconds -= 1
            fraction += 1000
        }
        let whole = plain.format(Date(timeIntervalSince1970: TimeInterval(seconds)))
        guard fraction != 0 else { return whole }
        return String(whole.dropLast()) + "." + String(format: "%03lld", fraction) + "Z"
    }

    /// `YYYY-MM-DD` for backup file names, in the given calendar's time zone.
    public static func dayStamp(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// A lowercase UUID, the form every id in the data file takes.
public enum LifeboatID {
    public static func make() -> String { UUID().uuidString.lowercased() }

    public static func isValid(_ string: String) -> Bool {
        let groups = [8, 4, 4, 4, 12]
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == groups.count else { return false }
        for (part, length) in zip(parts, groups) {
            guard part.utf8.count == length else { return false }
            for byte in part.utf8 {
                let isDigit = byte >= 0x30 && byte <= 0x39
                let isLowerHex = byte >= 0x61 && byte <= 0x66
                guard isDigit || isLowerHex else { return false }
            }
        }
        return true
    }
}
