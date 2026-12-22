import AppKit

/// Notices a file being dragged anywhere on the Mac, so the lip on a screen without a
/// notch can pop out to meet it. Needs no permission: it sees that the mouse button went
/// down and that the drag's pasteboard changed, and looks only at whether files are on
/// it, never which.
///
/// Costs one wake-up a click, and ten checks a second while the button is held down.
@MainActor
final class FileDragWatcher {
    /// The drag's position as it moves, on screen; nil once it's over.
    var onChange: ((CGPoint?) -> Void)?

    private(set) var isDragging = false
    private var monitor: Any?
    private var timer: Timer?
    private var spotter = FileDragSpotter(changeCount: 0)
    private let pasteboard = NSPasteboard(name: .drag)

    func start() {
        guard monitor == nil else { return }
        // Presses in this app aren't reported, so dragging a result out of the panel
        // doesn't count.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
            MainActor.assumeIsolated { self.pressed() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        finish()
    }

    /// The drag is known to be over, though the button may still be down.
    func dragEnded() { finish() }

    private func pressed() {
        finish()
        spotter = FileDragSpotter(changeCount: pasteboard.changeCount)
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { self.check() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            finish()
            return
        }
        guard spotter.isFileDrag(changeCount: pasteboard.changeCount,
                                 hasFiles: { pasteboard.types?.contains(.fileURL) ?? false })
        else {
            // Something else is being dragged now, in the same press.
            if isDragging {
                isDragging = false
                onChange?(nil)
            }
            return
        }
        isDragging = true
        onChange?(NSEvent.mouseLocation)
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        guard isDragging else { return }
        isDragging = false
        onChange?(nil)
    }
}

/// Whether what's happening since the button went down is a file being dragged. The
/// pasteboard keeps the last drag's files until the next one, so only a change counts.
struct FileDragSpotter {
    private var changeCount: Int
    private var found = false

    init(changeCount: Int) { self.changeCount = changeCount }

    mutating func isFileDrag(changeCount now: Int, hasFiles: () -> Bool) -> Bool {
        // The files can arrive a moment after the change itself, so until they do it keeps
        // looking. Once found they stay, unless the pasteboard changes again.
        if now != changeCount {
            found = hasFiles()
            if found { changeCount = now }
        }
        return found
    }
}
