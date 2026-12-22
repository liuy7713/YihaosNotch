import AppKit
import SwiftUI
import os

/// Visual language: pure black that disappears into the bezel, white text at a few
/// fixed opacities, and colour only where it carries meaning (album art, calendars,
/// battery state).
enum Theme {
    static var primary: Color { onGlass ? glassPrimary : blackPrimary }
    static var secondary: Color { onGlass ? glassSecondary : blackSecondary }
    /// The faintest text, so at least 4.5:1 on black: the minimum for small text.
    static var tertiary: Color { onGlass ? glassTertiary : blackTertiary }
    static let tertiaryLevels = (normal: 0.46, increased: 0.66)
    /// Brighter on glass, which is never quite black.
    static let glassLevels = (primary: 1.0, secondary: 0.82, tertiary: 0.72)

    private static let blackPrimary = white(0.94, increased: 1)
    private static let blackSecondary = white(0.58, increased: 0.8)
    private static let blackTertiary = white(tertiaryLevels.normal, increased: tertiaryLevels.increased)
    // With Increase Contrast on, the panel is black.
    private static let glassPrimary = Color.white.opacity(glassLevels.primary)
    private static let glassSecondary = Color.white.opacity(glassLevels.secondary)
    private static let glassTertiary = Color.white.opacity(glassLevels.tertiary)

    static let hairline = white(0.09, increased: 0.3)
    static let fill = white(0.07, increased: 0.14)
    static let fillStrong = white(0.13, increased: 0.26)

    /// White at `opacity`, or at `increased` while Increase Contrast is on. Still a
    /// plain Color, resolved wherever it's drawn, so it follows the setting live.
    /// (Read from the system: AppKit doesn't hand out high-contrast appearances.)
    static func white(_ opacity: Double, increased: Double) -> Color {
        Color(nsColor: NSColor(name: nil) { _ in
            NSColor(white: 1, alpha: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? increased : opacity)
        })
    }

    /// The open panel is glass (see `NotchViewModel.updateLook`). Read as a view's body
    /// runs, not as it's drawn: SwiftUI keeps a colour it has already worked out. So the
    /// panel is rebuilt when this changes.
    static var onGlass: Bool {
        get { glassFlag.withLock { $0 } }
        set { glassFlag.withLock { $0 = newValue } }
    }
    private static let glassFlag = OSAllocatedUnfairLock(initialState: false)

    static let charge = Color(red: 0.40, green: 0.86, blue: 0.50)
    static let low = Color(red: 1.00, green: 0.38, blue: 0.34)
    /// Something is waiting for the user.
    static let attention = Color(red: 1.00, green: 0.64, blue: 0.26)
    static var today: Color { onGlass ? glassToday : blackToday }
    private static let blackToday = Color(red: 1.00, green: 0.33, blue: 0.30)
    private static let glassToday = Color(nsColor: GlassLook.readable(NSColor(blackToday)))

    /// Overshoots by under 1%, so the shape plus its shadow stays inside the panel
    /// window's margins even at the peak.
    static let open = Animation.spring(response: 0.42, dampingFraction: 0.85)
    /// Slightly softer than before, with a whisper of overshoot so the shape settles
    /// into the notch rather than stopping dead. Any undershoot hides inside the
    /// hardware notch.
    static let close = Animation.spring(response: 0.40, dampingFraction: 0.86)
    /// Back to the lip on a screen without a notch, where any undershoot would show.
    static let toLip = Animation.spring(response: 0.40, dampingFraction: 1)
    static let nudge = Animation.spring(response: 0.30, dampingFraction: 0.68)
    /// Swapping what an area shows (calendar ↔ camera ↔ timer, presets ↔ countdown…).
    static let swap = Animation.spring(response: 0.36, dampingFraction: 0.9)

    static func swapAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : swap
    }
}

extension AnyTransition {
    /// Outgoing content fades quickly; incoming content starts a beat later and
    /// settles in from slightly smaller, so the two never read as a double exposure.
    /// Reduce Motion gets a plain crossfade.
    static func contentSwap(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.97))
                .animation(Theme.swap.delay(0.1)),
            removal: .opacity.animation(.easeOut(duration: 0.12))
        )
    }
}

/// Shrinks slightly on press (with Reduce Motion, only dims). Used for every
/// tappable control in the notch.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Pressable(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct Pressable: View {
        let label: Configuration.Label
        let isPressed: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            label
                .scaleEffect(isPressed && !reduceMotion ? 0.88 : 1)
                .opacity(isPressed ? 0.7 : 1)
                .animation(reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.2, dampingFraction: 0.7),
                           value: isPressed)
        }
    }
}

/// A soft rounded highlight that appears while the pointer is over the view.
struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat = 8
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(hovering ? Theme.fill : .clear)
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

extension View {
    func hoverHighlight(cornerRadius: CGFloat = 8) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius))
    }
}
