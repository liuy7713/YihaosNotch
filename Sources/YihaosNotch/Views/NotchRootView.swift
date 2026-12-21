import SwiftUI

/// The black shape that morphs between the hardware notch, a live activity, and the
/// open panel. Everything else is drawn inside it.
struct NotchRootView: View {
    @Environment(NotchViewModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = model.shapeSize
        let shape = NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius)
        let isOpen = model.state == .open
        let onGlass = isOpen && model.usesGlass
        // Clears to glass as it opens; closing, it's black at once, so the shape that
        // shrinks into the notch is too.
        let clearing: Animation? = onGlass ? .easeOut(duration: 0.25) : nil

        ZStack(alignment: .top) {
            Color.black
                .animation(clearing) { $0.opacity(onGlass ? GlassLook.dim : 1) }
                // Leaves the glass's bright rim undimmed.
                .padding([.horizontal, .bottom], onGlass ? 1 : 0)
            content
                .padding(.horizontal, model.topRadius)
                // Without this, a view leaving the ZStack drops behind Color.black for
                // its removal transition and appears to vanish on the first frame.
                .zIndex(1)
        }
        .frame(width: size.width + model.topRadius * 2, height: size.height)
        .clipShape(shape)
        // Always present, with only its opacity animated, so the shadow tracks the
        // morphing shape. (Inserting or removing it with a transition freezes the removed
        // copy at its old size, which shows as a large grey rectangle mid-animation.)
        // Sized to fit the panel window's 10–12 pt margin.
        .background(
            shape
                .fill(Color.black)
                .shadow(color: .black.opacity(isOpen ? 0.5 : 0), radius: 7, y: 4)
                // Glass has a shadow of its own, and shows what's behind it.
                .animation(clearing) { $0.opacity(onGlass ? 0 : 1) }
        )
        .background {
            // Only while open: glass is redrawn whenever something moves behind it.
            if onGlass, #available(macOS 26, *) {
                Color.clear
                    .glassEffect(.regular, in: shape)
                    .environment(\.colorScheme, .dark)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(stateAnimation, value: model.state)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : Theme.close, value: model.activity?.kind)
    }

    @ViewBuilder
    private var content: some View {
        if model.state == .open {
            OpenPanelView()
                // Its colours are picked as it's built (see `Theme.onGlass`).
                .id(model.usesGlass)
                .frame(width: model.openSize.width, height: model.openSize.height)
                .transition(.asymmetric(insertion: panelInsertion, removal: panelRemoval))
        } else if let activity = model.activity {
            CompactActivityView(activity: activity)
                // Waits until the shape has mostly shrunk back, so the wings fade in
                // around the notch instead of inside a still-large panel.
                .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.22)))
        }
    }

    /// The content grows in a touch from the top as the shape opens; with Reduce
    /// Motion it only fades in.
    private var panelInsertion: AnyTransition {
        let fade = Animation.easeOut(duration: 0.22).delay(0.06)
        if reduceMotion { return .opacity.animation(fade) }
        return AnyTransition.opacity.combined(with: .scale(scale: 0.96, anchor: .top)).animation(fade)
    }

    /// On close the content draws in towards the notch: it shrinks toward the top and
    /// fades a little ahead of the shape, so the shape never shrinks around visibly
    /// clipped content. (No blur: blurring made every frame redraw the panel's text on
    /// the CPU, the app's single largest energy cost.)
    private var panelRemoval: AnyTransition {
        if reduceMotion { return .opacity.animation(.easeIn(duration: 0.12)) }
        return AnyTransition.opacity
            .combined(with: .scale(scale: 0.9, anchor: .top))
            // Ease-out: the fade starts on the very first frame, in step with the shape.
            .animation(.easeOut(duration: 0.2))
    }

    private var stateAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.15) }
        return switch model.state {
        case .open: Theme.open
        case .arming: Theme.nudge
        case .closed: Theme.close
        }
    }
}
