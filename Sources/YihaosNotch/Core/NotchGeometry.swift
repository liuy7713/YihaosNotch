import CoreGraphics

/// How far a file being dragged has come, on a screen without a notch: the lip pops out
/// as soon as the drag begins, says what it's for as the file gets near, and outlines a
/// place to let go. (On a MacBook's notch, the panel opens as the file reaches it.)
enum DragPull: Equatable {
    case far, near, over

    var size: CGSize {
        switch self {
        case .far: CGSize(width: 96, height: 18)
        case .near: CGSize(width: 148, height: 32)
        case .over: CGSize(width: 168, height: 40)
        }
    }

    /// How close to the middle of the screen's top edge, in points, counts as near.
    static let nearDistance: CGFloat = 240

    /// Something already showing is taller than the first step, so then the drag starts
    /// at the second, rather than hiding it behind something smaller.
    static func stage(distance: CGFloat, over: Bool, showingActivity: Bool) -> DragPull {
        if over { return .over }
        return showingActivity || distance <= nearDistance ? .near : .far
    }
}

/// The closed notch's measurements on the screen it's on: a MacBook's hardware notch,
/// or, on a screen without one, the app's own shape at the top centre.
struct NotchGeometry: Equatable {
    /// There's no hardware notch: at rest only a small lip shows, and what's happening
    /// is drawn in one narrow tab, as nothing is hidden in the middle.
    let isDrawn: Bool
    /// The width nothing can be drawn in, behind the hardware notch.
    let gap: CGFloat
    /// The closed notch's height (with something showing, if drawn) and the panel
    /// header's.
    let height: CGFloat

    static func hardware(_ notch: CGSize) -> NotchGeometry {
        NotchGeometry(isDrawn: false, gap: notch.width, height: notch.height)
    }

    /// As tall as the menu bar, so a tab ends where it does. A menu bar that hides
    /// itself measures nothing, and then it's a usual one's height.
    static func drawn(menuBarHeight: CGFloat) -> NotchGeometry {
        NotchGeometry(isDrawn: true, gap: 0, height: menuBarHeight >= 20 ? min(menuBarHeight, 40) : 28)
    }

    /// Small enough to sit above the menu bar's words, and still be noticed.
    static let lip = CGSize(width: 56, height: 5)

    /// What the closed notch is showing.
    enum Showing: Equatable {
        case nothing
        /// The width of each wing beside a hardware notch, and of the tab without one.
        case activity(wing: CGFloat, tab: CGFloat)
        case drag(DragPull)
    }

    /// The black shape's body (the flares sit outside it).
    func closedSize(_ showing: Showing) -> CGSize {
        guard isDrawn else {
            if case .activity(let wing, _) = showing { return CGSize(width: gap + wing * 2, height: height) }
            return CGSize(width: gap, height: height)
        }
        return switch showing {
        case .nothing: Self.lip
        case .activity(_, let tab): CGSize(width: tab, height: height)
        case .drag(let pull): pull.size
        }
    }

    /// Swollen a little under the pointer, before it opens.
    func armedSize(_ showing: Showing) -> CGSize {
        let size = closedSize(showing)
        return CGSize(width: size.width + 20, height: size.height + 6)
    }

    func radii(_ showing: Showing, armed: Bool) -> (top: CGFloat, bottom: CGFloat) {
        if isDrawn {
            switch showing {
            case .nothing: return armed ? (3, 6) : (2, 3)
            case .drag(.far): return (4, 8)
            case .drag: return (5, 12)
            case .activity: break
            }
        }
        return (5, armed ? 13 : 11)
    }
}
