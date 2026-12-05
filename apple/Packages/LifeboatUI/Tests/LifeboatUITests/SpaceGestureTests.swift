import Foundation
import Testing
@testable import LifeboatUI

@Suite("Switching Spaces by swipe and by wheel")
struct SpaceGestureTests {
    @Test("a two-finger swipe to the left past the threshold goes to the next Space, once")
    func swipe() {
        var recognizer = SpaceSwipeRecognizer()
        #expect(recognizer.handle(phase: .began, isMomentum: false, deltaX: 0, deltaY: 0, at: 0) == nil)
        var steps: [SpaceStep] = []
        for index in 1...9 {
            if let step = recognizer.handle(phase: .changed, isMomentum: false, deltaX: -6, deltaY: 0.5, at: Double(index) * 0.01) {
                steps.append(step)
            }
        }
        // 54 points of travel: one switch at 50, and the rest period swallows what follows.
        #expect(steps == [1])
        #expect(recognizer.isSideways)
        #expect(recognizer.handle(phase: .changed, isMomentum: false, deltaX: -60, deltaY: 0, at: 0.2) == nil, "inside the rest period")
        // After the rest, the same gesture can go on to the Space after.
        var later: [SpaceStep] = []
        for index in 0..<10 {
            if let step = recognizer.handle(phase: .changed, isMomentum: false, deltaX: -6, deltaY: 0, at: 0.5 + Double(index) * 0.01) {
                later.append(step)
            }
        }
        #expect(later == [1])
        #expect(recognizer.handle(phase: .ended, isMomentum: false, deltaX: 0, deltaY: 0, at: 1) == nil)
        #expect(!recognizer.isSideways)
    }

    @Test("a swipe to the right goes to the previous Space")
    func swipeBack() {
        var recognizer = SpaceSwipeRecognizer()
        _ = recognizer.handle(phase: .began, isMomentum: false, deltaX: 0, deltaY: 0, at: 0)
        var steps: [SpaceStep] = []
        for index in 1...6 {
            if let step = recognizer.handle(phase: .changed, isMomentum: false, deltaX: 10, deltaY: 0, at: Double(index) * 0.01) {
                steps.append(step)
            }
        }
        #expect(steps == [-1])
    }

    @Test("scrolling the list up and down never switches Space")
    func verticalScroll() {
        var recognizer = SpaceSwipeRecognizer()
        _ = recognizer.handle(phase: .began, isMomentum: false, deltaX: 0, deltaY: 0, at: 0)
        for index in 1...40 {
            // Mostly vertical, drifting sideways as fingers do.
            #expect(recognizer.handle(phase: .changed, isMomentum: false, deltaX: -3, deltaY: 12, at: Double(index) * 0.01) == nil)
        }
        #expect(!recognizer.isSideways)
    }

    @Test("the coasting after the fingers lift counts for nothing")
    func momentum() {
        var recognizer = SpaceSwipeRecognizer()
        _ = recognizer.handle(phase: .began, isMomentum: false, deltaX: 0, deltaY: 0, at: 0)
        _ = recognizer.handle(phase: .changed, isMomentum: false, deltaX: -20, deltaY: 0, at: 0.01)
        _ = recognizer.handle(phase: .ended, isMomentum: false, deltaX: 0, deltaY: 0, at: 0.02)
        for index in 0..<20 {
            #expect(recognizer.handle(phase: .changed, isMomentum: true, deltaX: -30, deltaY: 0, at: 0.03 + Double(index) * 0.01) == nil)
        }
    }

    @Test("halfway through a swipe the sidebar knows, so it can give one tap")
    func halfway() {
        var recognizer = SpaceSwipeRecognizer()
        _ = recognizer.handle(phase: .began, isMomentum: false, deltaX: 0, deltaY: 0, at: 0)
        _ = recognizer.handle(phase: .changed, isMomentum: false, deltaX: -10, deltaY: 0, at: 0.01)
        #expect(!recognizer.isPastHalfway)
        _ = recognizer.handle(phase: .changed, isMomentum: false, deltaX: -18, deltaY: 0, at: 0.02)
        #expect(recognizer.isPastHalfway)
        // Letting go before the threshold switches nothing.
        #expect(recognizer.handle(phase: .ended, isMomentum: false, deltaX: 0, deltaY: 0, at: 0.03) == nil)
        #expect(!recognizer.isPastHalfway)
    }

    @Test("a mouse wheel: one notch is one Space whatever its size, at most 25 a second")
    func wheel() {
        var recognizer = SpaceWheelRecognizer()
        #expect(recognizer.handle(deltaX: 1, isPrecise: false, at: 0) == 1)
        // A fast notch is reported bigger, not as more notches.
        #expect(recognizer.handle(deltaX: -14, isPrecise: false, at: 0.1) == -1)
        #expect(recognizer.handle(deltaX: 0, isPrecise: false, at: 0.2) == nil)
        // Faster than the limit: dropped.
        #expect(recognizer.handle(deltaX: 1, isPrecise: false, at: 0.3) == 1)
        #expect(recognizer.handle(deltaX: 1, isPrecise: false, at: 0.31) == nil)
        #expect(recognizer.handle(deltaX: 1, isPrecise: false, at: 0.35) == 1)
    }

    @Test("a smooth-scrolling wheel sums its small events, and a pause forgets the sum")
    func smoothWheel() {
        var recognizer = SpaceWheelRecognizer()
        var steps: [SpaceStep] = []
        for index in 0..<7 {
            if let step = recognizer.handle(deltaX: 5, isPrecise: true, at: Double(index) * 0.02) { steps.append(step) }
        }
        #expect(steps == [1], "35 points make one step of 30")
        // 20 points, a pause, then 20 more: neither part reaches 30, so nothing happens.
        var paused = SpaceWheelRecognizer()
        for index in 0..<4 { #expect(paused.handle(deltaX: -5, isPrecise: true, at: Double(index) * 0.02) == nil) }
        for index in 0..<4 { #expect(paused.handle(deltaX: -5, isPrecise: true, at: 1 + Double(index) * 0.02) == nil) }
    }
}
