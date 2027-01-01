import AppKit
import SwiftUI

/// Owns the overlay panel and turns pointer movement into notch state changes.
///
/// Hover mode: resting on the notch arms it (it swells slightly), and after
/// `hoverDelay` it opens with a haptic tick. Click mode: hovering only arms it, and a
/// click opens it. In both modes a two-finger swipe down on the notch opens it
/// immediately, and moving away closes it.
@MainActor
final class NotchController {
    var onOpen: (() -> Void)?
    /// Called whenever the panel closes, and when the user leaves or it has nowhere to be,
    /// open or not: for what mustn't go on without it. Says nothing about whether anyone saw
    /// what was on it.
    var onClose: (() -> Void)?
    /// Called while the pointer is on the open panel and it can be seen: not behind the lock
    /// screen, nor while Clean Keyboard has it.
    var onLook: (() -> Void)?
    /// Called just before `onClose` when it's the user who closes the open panel, by moving
    /// away, clicking elsewhere or opening Settings.
    var onDismiss: (() -> Void)?
    /// Called as the user steps away (see `userLeft`).
    var onUserLeft: (() -> Void)?
    /// Called when a waiting agent's wings are clicked.
    var onAgentClick: (() -> Bool)?

    private let viewModel: NotchViewModel
    private let settings: AppSettings
    private let convert: ConvertService
    private let ask: AskService
    private let content: AnyView
    private var panel: NotchPanel?
    private var gesturePanel: NotchGesturePanel?
    /// Only on a screen without a notch.
    private var fullScreenProbe: FullScreenProbe?
    /// Downward finger travel accumulated during the current scroll gesture.
    private var swipeDistance: CGFloat = 0
    private var screenFrame: CGRect = .zero
    private var observers: [NSObjectProtocol] = []
    private var armTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var staleHoverCheck: Task<Void, Never>?
    private var safetyTimer: Timer?
    /// Global mouse-move monitor, installed only while armed or open. When closed,
    /// the gesture window's tracking area reports the pointer reaching the notch, so
    /// mouse movement elsewhere on the system costs the app nothing.
    private var moveMonitor: Any?
    /// Global click monitor, for closing the panel on a click elsewhere. Like the move
    /// monitor it exists only while armed or open, so clicks elsewhere don't wake the
    /// app the rest of the time.
    private var clickMonitor: Any?
    /// After waking from sleep, a pointer that was left resting on the notch shouldn't
    /// open it by itself.
    private var armSuppressedUntil = Date.distantPast
    /// While set, the panel stays open wherever the pointer is (see `greet`).
    private var greetingUntil = Date.distantPast
    /// Clean Keyboard is running or just finished: the panel stays open wherever the
    /// pointer is, and outside clicks or Settings don't close it.
    private var heldOpen = false
    /// One of the panel's own right-click menus is open. It can reach past the panel, which
    /// mustn't fold away under it.
    private var menuIsOpen = false
    /// Sees a file drag begin, on a screen without a notch (see `DragPull`).
    private let dragWatcher = FileDragWatcher()
    /// A dragged file is over the notch itself.
    private var dragIsOver = false
    private var dragEnd: Task<Void, Never>?
    /// On a screen without a notch, the panel is out of sight behind something that covers
    /// even it, such as a slide show (see `visibilityChanged`).
    private var isHidden = false

    /// Development aid: `--preview-open` opens the panel at launch and keeps it open,
    /// so it can be screenshotted without hovering; `--preview-open SECONDS` closes it
    /// after that long, to see what's left of it.
    private var pinnedOpen = CommandLine.arguments.contains("--preview-open")
    private let previewSeconds = NotchController.previewSeconds(arguments: CommandLine.arguments)
    /// Development aid: `--preview-cycle` opens and closes the notch on a loop, so the
    /// animations can be recorded and tuned. Pointer-driven closing is off in this mode,
    /// so the panel really stays open for the full interval.
    private let previewCycle = CommandLine.arguments.contains("--preview-cycle")
    /// Room around the open shape for its shadow. The panel window is exactly the open
    /// hit area, so clicks just outside the visible panel are never swallowed by a
    /// transparent margin.
    private let sidePadding: CGFloat = 10
    private let bottomPadding: CGFloat = 14

    init(viewModel: NotchViewModel, settings: AppSettings, convert: ConvertService, ask: AskService,
         content: AnyView) {
        self.viewModel = viewModel
        self.settings = settings
        self.convert = convert
        self.ask = ask
        self.content = content
    }

    func start() {
        dragWatcher.onChange = { [weak self] position in self?.fileDragged(position) }
        layout()
        observeShape()
        observeSettings()
        ask.releaseKeyboard = { [weak self] in self?.panel?.releaseKeyboard() }
        convert.picker.releaseKeyboard = { [weak self] in self?.panel?.releaseKeyboard() }
        followQuestionBox()

        let relayout: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { self.layout() }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: relayout))
        for (name, isOpen) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    self.menuIsOpen = isOpen && self.viewModel.state == .open
                    if !isOpen { self.pointerMoved() }
                }
            })
        }
        // Windows above the menu bar can lose their ordering after sleep or a Space switch.
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                self.armSuppressedUntil = .now + 1
                self.layout()
            }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: relayout))

        // While the user is away (screen locked, display or Mac asleep, another user
        // switched in) no pointer events arrive to close the panel, so the camera mirror
        // could stay on. Close it as they leave, and lay out afresh when they're back.
        let away: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { self.userLeft() }
        }
        let back: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                self.armSuppressedUntil = .now + 1
                self.layout()
                self.viewModel.userReturned()
            }
        }
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main, using: away))
        }
        for name in [NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main, using: back))
        }
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(
            forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: away))
        observers.append(distributed.addObserver(
            forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: back))

        if pinnedOpen { open() }
        if let previewSeconds {
            Task {
                try? await Task.sleep(for: .seconds(previewSeconds))
                pinnedOpen = false
                close()
            }
        }
        if previewCycle { runPreviewCycle() }
    }

    nonisolated static func previewSeconds(arguments: [String]) -> Double? {
        guard let index = arguments.firstIndex(of: "--preview-open"), index + 1 < arguments.count,
              let seconds = Double(arguments[index + 1]), seconds > 0, seconds < 86_400 else { return nil }
        return seconds
    }

    private func runPreviewCycle() {
        Task {
            while true {
                try? await Task.sleep(for: .seconds(1.5))
                open()
                try? await Task.sleep(for: .seconds(1.5))
                close()
            }
        }
    }

    /// True while the notch is on screen to show a volume or brightness change: in
    /// the wings when closed, in the header when open. Not when hidden (nowhere to be, or
    /// covered), when the keys are left to macOS.
    var canShowLevelChange: Bool {
        screenFrame != .zero && !isHidden
    }

    // MARK: Layout

    /// Places the panels at the top centre of the screen the notch lives on (see
    /// `ScreenLocator`), or hides them and resets when there's none.
    private func layout() {
        guard let host = ScreenLocator.host else {
            hideAndReset()
            return
        }
        if viewModel.geometry != host.geometry { viewModel.geometry = host.geometry }
        screenFrame = host.screen.frame
        updateDragWatcher()

        let width = viewModel.openSize.width + viewModel.openTopRadius * 2 + sidePadding * 2
        let height = viewModel.openSize.height + bottomPadding
        let frame = CGRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - height,
                           width: width, height: height)

        let panel = self.panel ?? {
            let p = NotchPanel(contentRect: frame)
            let host = NotchHostingView(rootView: content)
            host.onPointerCrossing = { [weak self] in self?.pointerMoved() }
            p.contentView = host
            self.panel = p
            observers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: p, queue: .main
            ) { _ in
                MainActor.assumeIsolated { self.visibilityChanged() }
            })
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: p, queue: .main) { _ in
                    MainActor.assumeIsolated { self.keyboardMoved() }
                })
            }
            return p
        }()
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()

        let gesturePanel = self.gesturePanel ?? {
            let p = NotchGesturePanel(
                onCrossing: { [weak self] in self?.pointerMoved() },
                onScroll: { [weak self] event in self?.scrolled(event) },
                onClick: { [weak self] in self?.openFromClick() },
                fileDrop: .init(entered: { [weak self] urls in self?.filesArrived(urls, dropped: false) ?? false },
                                exited: { [weak self] in self?.filesLeft() },
                                ended: { [weak self] in self?.dragWatcher.dragEnded() },
                                dropped: { [weak self] urls in self?.filesArrived(urls, dropped: true) ?? false })
            )
            self.gesturePanel = p
            return p
        }()
        gesturePanel.orderFrontRegardless()
        updateGesturePanel()
        placeFullScreenProbe(host.geometry.isDrawn)

        visibilityChanged()
        // A pointer already sitting where a panel just moved gets no "entered" event.
        pointerMoved()
    }

    /// On a hardware notch nothing of an app's is beside it in full screen; without one, the
    /// app's own toolbar or tabs are under it (see `NotchViewModel.overFullScreen`).
    private func placeFullScreenProbe(_ wanted: Bool) {
        guard wanted else {
            fullScreenProbe?.orderOut(nil)
            if viewModel.overFullScreen { viewModel.overFullScreen = false }
            return
        }
        let probe = fullScreenProbe ?? {
            let p = FullScreenProbe()
            fullScreenProbe = p
            observers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: p, queue: .main
            ) { _ in
                MainActor.assumeIsolated { self.visibilityChanged() }
            })
            return p
        }()
        probe.place(on: screenFrame)
    }

    /// Being covered doesn't end anything by itself: the pointer can still be where the panel
    /// was, which would keep it open and the camera on, out of sight. So it closes as if the
    /// user had left, and nothing opens until it can be seen again.
    ///
    /// Asks whether the windows can be seen, not which Space is active: with two displays,
    /// another one's going full screen leaves this one's notch as it is.
    private func visibilityChanged() {
        guard let panel, screenFrame != .zero else { return }
        // With the panel itself out of sight (the screen locked, say) the probe tells nothing.
        if viewModel.geometry.isDrawn, let fullScreenProbe, panel.occlusionState.contains(.visible) {
            let full = !fullScreenProbe.occlusionState.contains(.visible)
            if viewModel.overFullScreen != full { viewModel.overFullScreen = full }
        }
        let hidden = viewModel.geometry.isDrawn && !panel.occlusionState.contains(.visible)
        guard hidden != isHidden else { return }
        isHidden = hidden
        // Clean Keyboard's countdown is on an overlay of its own, over full-screen apps
        // too, and it lets go of the panel when it ends (see `holdOpen`).
        if hidden {
            if !heldOpen { userLeft() }
        } else if pinnedOpen {
            open()
        } else {
            // The pointer may be resting there already.
            pointerMoved()
        }
    }

    /// Closes the panel (and the camera mirror with it) and stops following the pointer,
    /// even when `--preview-open` pins it. They may not have seen what was on it (see `onDismiss`).
    func userLeft() {
        armTask?.cancel()
        closeTask?.cancel()
        closeTask = nil
        stopPointerTracking()
        viewModel.state = .closed
        viewModel.showingCamera = false
        clearPull()
        panel?.ignoresMouseEvents = true
        onClose?()
        // Stopped straight away: the mirror's own stop waits for the close animation,
        // which may not run until the display wakes.
        onUserLeft?()
    }

    func hideAndReset() {
        armTask?.cancel()
        closeTask?.cancel()
        closeTask = nil
        stopPointerTracking()
        viewModel.state = .closed
        viewModel.showingCamera = false
        viewModel.showingTimer = false
        viewModel.showingAgents = false
        panel?.ignoresMouseEvents = true
        onClose?()
        // The mirror's own stop waits for an animation that a hidden window may never run.
        onUserLeft?()
        panel?.orderOut(nil)
        gesturePanel?.orderOut(nil)
        placeFullScreenProbe(false)
        screenFrame = .zero
        isHidden = false
        updateDragWatcher()
    }

    /// Follows what decides whether and where the notch shows.
    private func observeSettings() {
        withObservationTracking {
            _ = settings.showWithoutNotch
            _ = settings.convertDropEnabled
        } onChange: {
            Task { @MainActor in
                self.layout()
                self.observeSettings()
            }
        }
    }

    /// Keeps the invisible gesture window matched to the visible black shape, so a
    /// click on the notch or its live-activity wings lands on us and never on the
    /// menu-bar item hidden underneath.
    private func updateGesturePanel() {
        guard let gesturePanel, screenFrame != .zero else { return }
        let size: CGSize
        switch viewModel.state {
        case .open:
            gesturePanel.ignoresMouseEvents = true
            return
        case .arming:
            size = viewModel.shapeSize
        case .closed where viewModel.pull != nil:
            // A little easier to hit than it looks, while there's something to drop.
            size = CGSize(width: viewModel.closedSize.width + 20, height: viewModel.closedSize.height + 6)
        case .closed:
            // Covers the whole closed shape, so its tracking area can report the pointer
            // arriving (see `moveMonitor`). Over a bare notch it also covers the notch's
            // rounded bottom corners: a few menu-bar pixels, at 0.01 alpha.
            size = viewModel.closedSize
        }
        gesturePanel.setFrame(topCenteredRect(width: size.width, height: size.height), display: false)
        gesturePanel.ignoresMouseEvents = false
    }

    /// Re-runs `updateGesturePanel` whenever the shape's size or state changes. (`idle` and
    /// `wait` are for tests.)
    func observeShape(idle: @escaping @MainActor () -> TimeInterval = { SystemIdle.seconds },
                      wait: @escaping @MainActor (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        noteShown(idle: idle, wait: wait)
        withObservationTracking {
            _ = viewModel.state
            _ = viewModel.closedSize
            _ = viewModel.pull
            _ = viewModel.activity?.kind
        } onChange: {
            Task { @MainActor in
                // First, as it can change what shows (see `timePressing`).
                self.observeShape(idle: idle, wait: wait)
                self.updateGesturePanel()
            }
        }
    }

    private func keyboardMoved() {
        let hasIt = panel?.isKeyWindow == true
        convert.picker.isTyping = hasIt && convert.picker.isOpen
        ask.isTyping = hasIt && !convert.picker.isOpen
    }

    /// The panel can only take the keyboard while a box to type in is there, and does so by
    /// itself only when the button that opens it was clicked.
    private func followQuestionBox() {
        withObservationTracking {
            let picker = convert.picker
            let hasBox = viewModel.state == .open && (ask.phase != .closed || picker.isOpen) && !viewModel.showsCards
            panel?.takesKeyboard = hasBox
            if hasBox, ask.wantsKeyboard || picker.wantsKeyboard, panel?.isKeyWindow == false { panel?.makeKey() }
        } onChange: {
            Task { @MainActor in self.followQuestionBox() }
        }
    }

    // MARK: Hit areas (screen coordinates)

    private func topCenteredRect(width: CGFloat, height: CGFloat) -> CGRect {
        // +1 so the very top row of pixels counts as inside.
        CGRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - height, width: width, height: height + 1)
    }

    private var closedHitRect: CGRect {
        topCenteredRect(width: viewModel.closedSize.width + 12, height: viewModel.closedSize.height + 2)
    }

    private var armedHitRect: CGRect {
        topCenteredRect(width: viewModel.closedSize.width + 44, height: viewModel.closedSize.height + 14)
    }

    private var openHitRect: CGRect {
        topCenteredRect(width: viewModel.openSize.width + viewModel.openTopRadius * 2 + sidePadding * 2,
                        height: viewModel.openSize.height + bottomPadding)
    }

    // MARK: Pointer handling

    private func pointerMoved() {
        guard screenFrame != .zero, !isHidden else { return }
        let p = NSEvent.mouseLocation
        switch viewModel.state {
        case .closed:
            guard p.y > screenFrame.maxY - 60, closedHitRect.contains(p),
                  Date.now >= armSuppressedUntil
            else { return }
            // Dragging a file or a selection past the notch doesn't open it by hovering;
            // dragged files do, through the gesture window.
            guard NSEvent.pressedMouseButtons == 0 else { return }
            arm()
        case .arming:
            if !armedHitRect.contains(p) { disarm() }
        case .open:
            // A drag that ended without a drop (Esc, or let go elsewhere) leaves the
            // well. Checked again a moment later, since a real drop also starts with
            // the button coming up.
            if convert.phase == .hovering, NSEvent.pressedMouseButtons == 0, staleHoverCheck == nil {
                staleHoverCheck = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(400))
                    guard let self else { return }
                    self.staleHoverCheck = nil
                    if self.convert.phase == .hovering, NSEvent.pressedMouseButtons == 0 { self.convert.endHover() }
                }
            }
            // A result or a held file being dragged out, or one being moved to another place,
            // keeps the panel open until it's let go, wherever the pointer wanders. A file being dragged in doesn't: one passing
            // by on its way elsewhere lets the panel close as usual.
            if menuIsOpen || convert.isDraggingOut
                || (NSEvent.pressedMouseButtons != 0 && (convert.phase == .finished || convert.showingLast || convert.isReordering)) {
                closeTask?.cancel()
                closeTask = nil
            } else if openHitRect.contains(p) {
                closeTask?.cancel()
                closeTask = nil
                ask.seen()
                if !heldOpen, panel?.occlusionState.contains(.visible) == true { onLook?() }
            } else if ask.holdsPanel || convert.picker.isTyping {
                // Typing or reading takes the eyes off the pointer. A click elsewhere closes it.
                closeTask?.cancel()
                closeTask = nil
            } else if closeTask == nil, !previewCycle, !heldOpen, Date.now >= greetingUntil {
                scheduleClose()
            }
        }
    }

    /// Clicks on the notch itself land on the gesture window (see `updateGesturePanel`),
    /// so the global monitor only matters for closing the panel on an outside click.
    private func clickedElsewhere() {
        guard viewModel.state == .open, !previewCycle, !heldOpen, !menuIsOpen,
              !openHitRect.contains(NSEvent.mouseLocation) else { return }
        close()
    }

    /// Two-finger swipe down on the notch opens it straight away. Momentum events and
    /// mostly sideways scrolls are ignored.
    private func scrolled(_ event: NSEvent) {
        guard viewModel.state != .open else { return }
        if event.phase == .began || event.phase == .mayBegin { swipeDistance = 0 }
        guard event.momentumPhase.isEmpty else { return }

        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
            // With natural scrolling, fingers moving down produce positive deltas.
            swipeDistance += event.isDirectionInvertedFromDevice ? delta : -delta
        }
        if swipeDistance > 6 {
            swipeDistance = 0
            open()
        }
        if event.phase == .ended || event.phase == .cancelled { swipeDistance = 0 }
    }

    /// Folds the panel away (Settings is opening beneath it). The pointer may still be
    /// near the notch, so it isn't allowed to reopen it straight away.
    func dismissPanel() {
        guard viewModel.state == .open, !heldOpen else { return }
        armSuppressedUntil = .now + 1
        close()
    }

    /// Keeps the panel open (opening it if need be) while Clean Keyboard shows its
    /// countdown; letting go closes it as usual once the pointer is elsewhere.
    func holdOpen(_ hold: Bool) {
        guard hold != heldOpen else { return }
        heldOpen = hold
        if hold {
            viewModel.showingCamera = false
            open()
        } else if isHidden {
            userLeft()
        } else {
            pointerMoved()
        }
    }

    /// Opens the panel for a few seconds wherever the pointer is, so someone who has
    /// just finished the welcome screen sees where the app lives.
    func greet() {
        greetingUntil = .now + 2.5
        open()
        Task {
            try? await Task.sleep(for: .seconds(2.6))
            pointerMoved()
        }
    }

    private func arm() {
        viewModel.state = .arming
        startPointerTracking()
        guard settings.openTrigger == .hover else { return }
        armTask?.cancel()
        armTask = Task { [weak self, delay = settings.hoverDelay] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.viewModel.state == .arming else { return }
            // A drag that began after the notch armed (a file or a window passing by).
            guard NSEvent.pressedMouseButtons == 0 else {
                self.disarm()
                return
            }
            self.open()
        }
    }

    private func disarm() {
        armTask?.cancel()
        viewModel.state = .closed
        stopPointerTracking()
    }

    /// Files dragged onto the closed notch open it on the drop target: ready to convert,
    /// or saying why it can't, so a drop never silently does nothing. Without a hardware
    /// notch it only pops out further, and opens once they're dropped.
    private func filesArrived(_ urls: [URL], dropped: Bool) -> Bool {
        guard convert.reacts(to: urls), screenFrame != .zero else { return false }
        if viewModel.geometry.isDrawn, !dropped {
            dragEnd?.cancel()
            dragIsOver = true
            if viewModel.state == .arming { disarm() }
            viewModel.pull = .over
            return true
        }
        if dropped { convert.stage(urls) } else { convert.hover(urls) }
        open()
        return true
    }

    private func filesLeft() {
        dragIsOver = false
        guard viewModel.pull != nil else { return }
        // One that wasn't seen starting (or was let go of) leaves nothing to follow.
        fileDragged(dragWatcher.isDragging ? NSEvent.mouseLocation : nil)
    }

    /// Follows a file dragged anywhere on the screen, on a screen without a notch.
    private func fileDragged(_ position: CGPoint?) {
        guard let position else {
            // A drop also starts with the button coming up, and opens the panel a moment
            // later, so what it's dropped on doesn't shrink away first.
            dragEnd?.cancel()
            dragEnd = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                self.clearPull()
            }
            return
        }
        dragEnd?.cancel()
        guard viewModel.geometry.isDrawn, screenFrame != .zero, !isHidden, viewModel.state != .open
        else { return }
        if viewModel.state == .arming { disarm() }
        let pull = DragPull.stage(distance: hypot(position.x - screenFrame.midX, position.y - screenFrame.maxY),
                                  over: dragIsOver, showingActivity: viewModel.activity != nil)
        if viewModel.pull != pull { viewModel.pull = pull }
    }

    private func updateDragWatcher() {
        if viewModel.geometry.isDrawn, screenFrame != .zero, settings.convertDropEnabled {
            dragWatcher.start()
        } else {
            dragWatcher.stop()
            clearPull()
        }
    }

    private func clearPull() {
        dragEnd?.cancel()
        dragIsOver = false
        if viewModel.pull != nil { viewModel.pull = nil }
    }

    /// A click on the timer's wings opens on the timer; any other way in (hovering,
    /// swiping) opens on the calendar, so a long focus timer doesn't hide the agenda.
    /// A click on a waiting agent goes to its app instead: there's nothing to do here.
    private func openFromClick() {
        let target = ClickTarget(viewModel.activity)
        if target == .agents {
            // What was there a moment ago is what was meant: don't leap to another app over
            // something that has only just come up under the pointer.
            guard canBeMeant() else {
                open()
                return
            }
            if onAgentClick?() == true {
                disarm()
                armSuppressedUntil = .now + 1
                return
            }
        }
        open(target)
    }

    /// What the closed notch shows and since when.
    private var shown: (kind: String?, since: Date) = (nil, .distantPast)
    private static let readingTime: TimeInterval = 0.5

    /// It has been there for long enough to have been read.
    func canBeMeant(at now: Date = .now) -> Bool {
        shown.kind == viewModel.activity?.kind && now.timeIntervalSince(shown.since) > Self.readingTime
    }

    /// Times it first, as that can change what shows.
    func noteShown(idle: @escaping @MainActor () -> TimeInterval, wait: @escaping @MainActor (Double) async -> Void) {
        viewModel.timePressing(idle: idle, wait: wait)
        let kind = viewModel.activity?.kind
        if kind != shown.kind { shown = (kind, .now) }
    }

    private func open(_ target: ClickTarget = .overview) {
        armTask?.cancel()
        closeTask?.cancel()
        closeTask = nil
        // (Clean Keyboard still holds it open while hidden, to be there afterwards.)
        guard viewModel.state != .open, screenFrame != .zero, !isHidden || heldOpen else { return }
        viewModel.acknowledgeTimerDone()
        clearPull()
        viewModel.prepare(for: target)
        viewModel.state = .open
        panel?.ignoresMouseEvents = false
        if settings.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        startPointerTracking()
        onOpen?()
    }

    private func scheduleClose() {
        let grace = settings.openTrigger == .hover ? 0.15 : 0.4
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(grace))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    private func close() {
        guard !pinnedOpen else { return }
        closeTask?.cancel()
        closeTask = nil
        viewModel.state = .closed
        panel?.ignoresMouseEvents = true
        stopPointerTracking()
        onDismiss?()
        onClose?()
    }

    /// While armed or open: a global monitor follows the pointer over other apps, and
    /// tracking areas on both windows report it crossing ours. The slow poll only guards
    /// against a missed event leaving the notch stuck armed or open.
    private func startPointerTracking() {
        if moveMonitor == nil {
            moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
                MainActor.assumeIsolated { self.pointerMoved() }
            }
        }
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
                MainActor.assumeIsolated { self.clickedElsewhere() }
            }
        }
        guard safetyTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { self.pointerMoved() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        safetyTimer = timer
    }

    private func stopPointerTracking() {
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
        moveMonitor = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        safetyTimer?.invalidate()
        safetyTimer = nil
    }
}
