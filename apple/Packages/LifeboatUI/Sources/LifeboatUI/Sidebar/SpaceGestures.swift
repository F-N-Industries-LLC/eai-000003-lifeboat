import Foundation

// Switching Spaces with a two-finger swipe or a mouse wheel over the sidebar. Both are small
// state machines over numbers, with no AppKit in them, so the thresholds can be tested exactly.
//
// The rules follow what the Search browser (MIT, github.com/driceroland/Search) learned in use;
// see NOTICE in this package. The code is our own.

/// Which way to go: +1 to the next Space, -1 to the previous one.
public typealias SpaceStep = Int

/// A two-finger swipe on a trackpad.
///
/// - Only a gesture that sets off clearly sideways is taken; a vertical scroll that drifts is not.
/// - A switch happens when the fingers have travelled `threshold` points.
/// - After a switch there is a rest period. Movement during it is ignored, so the stroke back to
///   where the fingers started cannot undo the switch.
/// - Momentum (the coasting after the fingers lift) never counts.
public struct SpaceSwipeRecognizer: Equatable, Sendable {
    public enum Phase: Sendable { case began, changed, ended, cancelled }

    /// Points of sideways travel that make one switch.
    public var threshold: Double = 50
    /// Seconds after a switch during which movement is ignored.
    public var restPeriod: TimeInterval = 0.35
    /// Travel before the direction of the gesture is decided.
    public var decisionDistance: Double = 6
    /// Sideways travel must be this many times the vertical travel to count as sideways.
    public var sidewaysRatio: Double = 2

    private enum Course: Equatable, Sendable { case undecided, sideways, vertical }
    private var course: Course = .undecided
    private var travelX = 0.0
    private var travelY = 0.0
    private var restUntil: TimeInterval = 0
    private var isTracking = false
    /// True from the moment the travel passes half the threshold: where the view may give a light tap.
    public private(set) var isPastHalfway = false

    public init() {}

    /// Feeds one scroll event. `deltaX` is negative when the fingers move left (natural scrolling
    /// as macOS reports it). Returns a step when this event completes a switch.
    public mutating func handle(phase: Phase, isMomentum: Bool, deltaX: Double, deltaY: Double,
                                at time: TimeInterval) -> SpaceStep? {
        if isMomentum { return nil }
        switch phase {
        case .began:
            course = .undecided
            travelX = 0
            travelY = 0
            isTracking = true
            isPastHalfway = false
            return nil
        case .ended, .cancelled:
            isTracking = false
            course = .undecided
            isPastHalfway = false
            return nil
        case .changed:
            guard isTracking else { return nil }
            if time < restUntil { return nil }
            travelX += deltaX
            travelY += deltaY
            if course == .undecided, abs(travelX) + abs(travelY) >= decisionDistance {
                course = abs(travelX) >= abs(travelY) * sidewaysRatio ? .sideways : .vertical
            }
            guard course == .sideways else { return nil }
            isPastHalfway = abs(travelX) >= threshold / 2
            guard abs(travelX) >= threshold else { return nil }
            // Fingers moving left bring in the next Space, as pages do.
            let step: SpaceStep = travelX < 0 ? 1 : -1
            travelX = 0
            travelY = 0
            isPastHalfway = false
            restUntil = time + restPeriod
            return step
        }
    }

    /// True while a sideways gesture is under way: the sidebar then leaves vertical scrolling alone.
    public var isSideways: Bool { course == .sideways }
}

/// A mouse wheel turned sideways (or turned with Shift held) over the sidebar.
///
/// - One notch is one step whatever its size, because macOS makes fast notches bigger, not more
///   numerous.
/// - A smooth-scrolling wheel sends many small events instead of notches; those are summed and
///   every `smoothThreshold` points make one step.
/// - At most `maximumRate` steps a second.
/// - A pause ends the turn, and what was summed is forgotten.
public struct SpaceWheelRecognizer: Equatable, Sendable {
    public var smoothThreshold: Double = 30
    public var maximumRate: Double = 25
    public var pause: TimeInterval = 0.25

    private var sum = 0.0
    private var lastEvent: TimeInterval = -.infinity
    private var lastStep: TimeInterval = -.infinity

    public init() {}

    /// Feeds one wheel event that has no gesture phase. `isPrecise` is true for a smooth-scrolling
    /// wheel. A wheel turned to the right gives a positive `deltaX` and goes to the next Space.
    public mutating func handle(deltaX: Double, isPrecise: Bool, at time: TimeInterval) -> SpaceStep? {
        guard deltaX != 0 else { return nil }
        if time - lastEvent > pause { sum = 0 }
        lastEvent = time
        let step: SpaceStep
        if isPrecise {
            sum += deltaX
            guard abs(sum) >= smoothThreshold else { return nil }
            step = sum > 0 ? 1 : -1
            sum = 0
        } else {
            step = deltaX > 0 ? 1 : -1
        }
        guard time - lastStep >= 1 / maximumRate else { return nil }
        lastStep = time
        return step
    }
}
