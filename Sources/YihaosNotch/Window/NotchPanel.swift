import AppKit
import SwiftUI

private extension NSWindow.CollectionBehavior {
    /// On every Space, and over full-screen apps too.
    static let everywhere: Self = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    /// On every Space but a full-screen app's.
    static let exceptFullScreen: Self = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
}

/// Borderless overlay that sits above the menu bar on every Space. It only becomes key while
/// there's a box to type in and the user has asked for it, so it never steals keyboard
/// focus. (Non-activating: the app they're in stays the active one meanwhile.)
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = .everywhere
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        // The app is almost never the active one, and tooltips are otherwise only
        // shown for active apps.
        allowsToolTipsWhenApplicationIsInactive = true
        // A click on the box takes the keyboard; one on a button doesn't.
        becomesKeyOnlyIfNeeded = true
    }

    /// A box to type in is showing.
    var takesKeyboard = false

    /// Gives the keyboard back to the window that had it.
    func releaseKeyboard() {
        guard isKeyWindow else { return }
        let takes = takesKeyboard
        makeFirstResponder(nil)
        takesKeyboard = false
        resignKey()
        takesKeyboard = takes
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }
}

/// Hosts the SwiftUI content. Lets the first click on an inactive panel hit controls
/// directly, and reports the pointer entering or leaving the panel, where global
/// event monitors can't see it.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    var onPointerCrossing: (@MainActor () -> Void)?

    required init(rootView: Content) {
        super.init(rootView: rootView)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointerCrossing?()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerCrossing?()
    }
}

/// An invisible window matched to the closed notch's visible shape (see
/// `NotchController.updateGesturePanel`). It receives trackpad scrolls and clicks on
/// the notch and its wings, so they never fall through to hidden menu-bar items, and
/// files dragged onto the notch.
final class NotchGesturePanel: NSPanel {
    /// Handlers for files dragged onto the closed notch: arriving and dropping return whether it
    /// takes them.
    struct FileDrop {
        let entered: @MainActor ([URL]) -> Bool
        let exited: @MainActor () -> Void
        /// The drag is over, wherever it ended: dropped, let go of, or cancelled with Esc.
        let ended: @MainActor () -> Void
        let dropped: @MainActor ([URL]) -> Bool
    }

    init(onCrossing: @escaping @MainActor () -> Void,
         onScroll: @escaping @MainActor (NSEvent) -> Void,
         onClick: @escaping @MainActor () -> Void,
         fileDrop: FileDrop) {
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        collectionBehavior = .everywhere
        // Fully transparent windows are click-through, so keep a trace of alpha.
        backgroundColor = NSColor(white: 0, alpha: 0.01)
        isOpaque = false
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        contentView = GestureView(onCrossing: onCrossing, onScroll: onScroll, onClick: onClick, fileDrop: fileDrop)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private final class GestureView: NSView {
        let onCrossing: @MainActor () -> Void
        let onScroll: @MainActor (NSEvent) -> Void
        let onClick: @MainActor () -> Void
        let fileDrop: FileDrop
        private var accepting = false

        init(onCrossing: @escaping @MainActor () -> Void,
             onScroll: @escaping @MainActor (NSEvent) -> Void,
             onClick: @escaping @MainActor () -> Void,
             fileDrop: FileDrop) {
            self.onCrossing = onCrossing
            self.onScroll = onScroll
            self.onClick = onClick
            self.fileDrop = fileDrop
            super.init(frame: .zero)
            // Only file drags: windows, text and links passing over the notch are
            // ignored, as before. Costs nothing until a file drag reaches the notch.
            registerForDraggedTypes([.fileURL])
            // While the pointer is over this window, global monitors stop seeing its
            // movement, so report entering, leaving and moving here instead. Moves only
            // flow while the pointer is over this small window.
            addTrackingArea(NSTrackingArea(rect: .zero,
                                           options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func mouseEntered(with event: NSEvent) { onCrossing() }
        override func mouseExited(with event: NSEvent) { onCrossing() }
        override func mouseMoved(with event: NSEvent) { onCrossing() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func scrollWheel(with event: NSEvent) { onScroll(event) }
        override func mouseDown(with event: NSEvent) { onClick() }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            accepting = fileDrop.entered(Self.files(sender))
            return accepting ? .copy : []
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            accepting ? .copy : []
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            accepting = false
            fileDrop.exited()
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            accepting = false
            fileDrop.ended()
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { accepting = false }
            return fileDrop.dropped(Self.files(sender))
        }

        private static func files(_ sender: NSDraggingInfo) -> [URL] {
            sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                  options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }
    }
}

/// Tells when a full-screen app has the notch's screen, on a screen without a notch: a clear
/// point in the corner that macOS shows on every Space but a full-screen app's. It asks about
/// this one screen, so another display's going full screen doesn't count, and needs no
/// permission and no polling.
final class FullScreenProbe: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = .exceptFullScreen
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func place(on screen: CGRect) {
        setFrame(CGRect(x: screen.minX, y: screen.maxY - 1, width: 1, height: 1), display: false)
        orderFrontRegardless()
    }
}
