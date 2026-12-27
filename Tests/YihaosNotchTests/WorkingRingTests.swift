import AppKit
import Testing
@testable import YihaosNotch

@MainActor
struct WorkingRingTests {
    @Test func itTurnsUnlessThereShouldBeLessMotion() {
        let ring = WorkingRingNSView()
        ring.update(track: .gray, arc: .white, turning: false)
        #expect(ring.arc.animation(forKey: WorkingRingNSView.animationKey) == nil)
        ring.update(track: .gray, arc: .white, turning: true)
        #expect(ring.arc.animation(forKey: WorkingRingNSView.animationKey) != nil)
        ring.update(track: .gray, arc: .white, turning: false)
        #expect(ring.arc.animation(forKey: WorkingRingNSView.animationKey) == nil)
    }

    /// A click on it is the row's.
    @Test func itLetsClicksThrough() {
        #expect(WorkingRingNSView().hitTest(CGPoint(x: 4.5, y: 4.5)) == nil)
    }

    @Test func itFollowsItsColours() {
        let ring = WorkingRingNSView()
        ring.update(track: .gray, arc: .white, turning: true)
        ring.update(track: .gray, arc: .red, turning: true)
        #expect(ring.arc.strokeColor == NSColor.red.cgColor)
    }
}
