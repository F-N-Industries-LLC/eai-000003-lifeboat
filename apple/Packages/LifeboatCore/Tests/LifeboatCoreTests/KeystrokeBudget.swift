import Foundation

/// The command bar's budget per keystroke (F7 requirement 6): 50 ms. A wall-clock budget means
/// something only when the test has the machine to itself, so it is checked exactly when
/// `LIFEBOAT_MEASURE_KEYSTROKE=1` is set, which apple/scripts/test.sh does for a run of these
/// tests alone. In the ordinary run, beside hundreds of other tests in a debug build, a loose bound
/// still catches a real slowdown without failing on the neighbours' load.
enum KeystrokeBudget {
    static var isMeasured: Bool { ProcessInfo.processInfo.environment["LIFEBOAT_MEASURE_KEYSTROKE"] == "1" }
    static var limit: Duration { isMeasured ? .milliseconds(50) : .milliseconds(250) }
}
