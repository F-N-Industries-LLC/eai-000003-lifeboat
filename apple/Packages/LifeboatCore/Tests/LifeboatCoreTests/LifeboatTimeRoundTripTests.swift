import Foundation
import Testing
@testable import LifeboatCore

/// Found by shared/integration: a time read from ".441Z" was written back as ".440Z", because the
/// system formatter truncates a binary fraction a hair under the millisecond.
@Suite("Times survive a read and write unchanged")
struct LifeboatTimeRoundTripTests {
    @Test("Every millisecond of a second is written back as it was read", arguments: [0, 1, 7, 99, 100, 440, 441, 499, 500, 501, 998, 999])
    func millisecondsSurvive(milliseconds: Int) throws {
        let text = String(format: "2026-12-05T16:38:30.%03dZ", milliseconds)
        let expected = milliseconds == 0 ? "2026-12-05T16:38:30Z" : text
        let date = try #require(LifeboatTime.parse(text))
        #expect(LifeboatTime.format(date) == expected)
        // And again: no drift over repeated round trips.
        #expect(LifeboatTime.format(try #require(LifeboatTime.parse(LifeboatTime.format(date)))) == expected)
    }

    @Test("Whole seconds keep no fraction, and times before 1970 round to the nearest millisecond")
    func wholeSecondsAndEarlyTimes() throws {
        #expect(LifeboatTime.format(Date(timeIntervalSince1970: 1_800_000_000)) == "2027-01-15T08:00:00Z")
        #expect(LifeboatTime.format(Date(timeIntervalSince1970: -0.25)) == "1969-12-31T23:59:59.750Z")
        #expect(LifeboatTime.format(Date(timeIntervalSince1970: 1_800_000_000.0004)) == "2027-01-15T08:00:00Z")
        #expect(LifeboatTime.format(Date(timeIntervalSince1970: 1_800_000_000.9996)) == "2027-01-15T08:00:01Z")
    }
}
