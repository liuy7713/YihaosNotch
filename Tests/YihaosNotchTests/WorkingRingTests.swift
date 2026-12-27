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

/// The bar of a conversion that can't say how far it's got.
@MainActor
struct WorkingBarTests {
    @Test func itGoesFromEndToEndOfTheRoomItHas() throws {
        let bar = WorkingBarNSView()
        #expect(bar.piece.animation(forKey: WorkingBarNSView.animationKey) == nil)
        for width in [200.0, 340] {
            bar.setFrameSize(NSSize(width: width, height: 5))
            let move = try #require(bar.piece.animation(forKey: WorkingBarNSView.animationKey) as? CABasicAnimation)
            #expect(bar.piece.frame == CGRect(x: 0, y: 0, width: width * 0.3, height: 5))
            #expect(move.fromValue as? Double == width * 0.15)
            #expect(move.toValue as? Double == width * 0.85)
        }
    }

    @Test func itLetsClicksThrough() {
        let bar = WorkingBarNSView()
        bar.setFrameSize(NSSize(width: 200, height: 5))
        #expect(bar.hitTest(CGPoint(x: 4, y: 2)) == nil)
    }
}
