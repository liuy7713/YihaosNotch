import CoreGraphics
import Testing
@testable import YihaosNotch

struct NotchGeometryTests {
    private let hardware = NotchGeometry.hardware(CGSize(width: 185, height: 32))
    private let drawn = NotchGeometry.drawn(menuBarHeight: 30)

    /// What a MacBook's notch measured before there was any other kind.
    @Test func aHardwareNotchIsAsItAlwaysWas() {
        #expect(hardware.closedSize(.nothing) == CGSize(width: 185, height: 32))
        #expect(hardware.closedSize(.activity(wing: 40, tab: 68)) == CGSize(width: 265, height: 32))
        #expect(hardware.armedSize(.nothing) == CGSize(width: 205, height: 38))
        #expect(hardware.armedSize(.activity(wing: 48, tab: 0)) == CGSize(width: 301, height: 38))
        for showing in [NotchGeometry.Showing.nothing, .activity(wing: 40, tab: 68)] {
            #expect(hardware.radii(showing, armed: false) == (5, 11))
            #expect(hardware.radii(showing, armed: true) == (5, 13))
        }
        // The panel opens as files reach it, so it never pops out.
        #expect(hardware.closedSize(.drag(.over)) == CGSize(width: 185, height: 32))
    }

    @Test func withoutOneOnlyALipShowsAtRest() {
        #expect(drawn.gap == 0)
        #expect(drawn.closedSize(.nothing) == NotchGeometry.lip)
        #expect(drawn.closedSize(.activity(wing: 40, tab: 68)) == CGSize(width: 68, height: 30))
        #expect(drawn.closedSize(.drag(.near)) == DragPull.near.size)
    }

    @Test(arguments: [(30.0, 30.0), (24, 24), (37, 37), (0, 28), (3, 28), (90, 40)])
    func aTabIsAsTallAsTheMenuBar(menuBar: CGFloat, height: CGFloat) {
        #expect(NotchGeometry.drawn(menuBarHeight: menuBar).height == height)
    }

    @Test func aDragPopsOutFurtherAsItNears() {
        #expect(DragPull.stage(distance: 900, over: false, showingActivity: false) == .far)
        #expect(DragPull.stage(distance: 240, over: false, showingActivity: false) == .near)
        #expect(DragPull.stage(distance: 10, over: true, showingActivity: false) == .over)
        // Never smaller than what was showing.
        #expect(DragPull.stage(distance: 900, over: false, showingActivity: true) == .near)
        #expect(DragPull.stage(distance: 900, over: true, showingActivity: true) == .over)
    }

    @Test func onlyAFreshDragOfFilesCounts() {
        // The last drag's files are still on the pasteboard.
        var click = FileDragSpotter(changeCount: 7)
        #expect(!click.isFileDrag(changeCount: 7) { true })
        // Text, or a window's tab.
        var text = FileDragSpotter(changeCount: 7)
        #expect(!text.isFileDrag(changeCount: 8) { false })
        // The files can come a moment after the change, and then it stays a file drag.
        #expect(text.isFileDrag(changeCount: 8) { true })
        #expect(text.isFileDrag(changeCount: 8) { false })
        // Until something else is dragged in the same press (the first cancelled with Esc).
        #expect(!text.isFileDrag(changeCount: 9) { false })
        #expect(text.isFileDrag(changeCount: 9) { true })
    }

    /// Clean Keyboard ends when its countdown's screen isn't there any more.
    @Test func aDisplayIsKnownByMoreThanItsSize() {
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let place = ScreenPlace(display: 1, frame: frame)
        #expect(place == ScreenPlace(display: 1, frame: frame))
        #expect(place != ScreenPlace(display: 2, frame: frame))
        #expect(place != ScreenPlace(display: 1, frame: CGRect(x: 0, y: 0, width: 1280, height: 720)))
    }

    /// Settings copied from a MacBook mustn't leave a desktop Mac without its panel.
    @Test func onlyALaptopCanTurnItOff() {
        #expect(ScreenLocator.drawsNotch(setting: true, isLaptop: true))
        #expect(!ScreenLocator.drawsNotch(setting: false, isLaptop: true))
        #expect(ScreenLocator.drawsNotch(setting: false, isLaptop: false))
    }

    /// Narrow is the point: less of the menu bar covered than by a notch and two wings.
    @MainActor
    @Test func tabsAreNarrowerThanANotchWithWings() {
        #expect(CompactActivityView.tabWidth(.music) == 68)
        let volume = LiveActivity.volume(level: 1, muted: false)
        #expect(CompactActivityView.tabWidth(volume) == 100)
        let long = LiveActivity.headphones(name: String(repeating: "Long name ", count: 9), symbol: "headphones")
        #expect(CompactActivityView.tabWidth(long) <= 170)
        // Counting down doesn't change the width; a Pomodoro's word does.
        #expect(CompactActivityView.tabWidth(.timer) < CompactActivityView.tabWidth(.timer, timerLabel: "Focus"))
        #expect(CompactActivityView.tabWidth(.converting(progress: 0.01)) == CompactActivityView.tabWidth(.converting(progress: 1)))
    }
}
