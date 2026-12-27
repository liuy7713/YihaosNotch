import AppKit
import SwiftUI

/// Lies over a result or a held file so it can be dragged straight into Mail, Messages, a
/// folder or a browser's upload box: every file it stands for, each an item of its own.
/// (SwiftUI's `onDrag` can only offer one.)
struct DragOutArea: NSViewRepresentable {
    let convert: ConvertService
    /// For a drag that begins as something else (see `DragOutHandle`).
    var handle: DragOutHandle?
    let files: () async -> [URL]

    func makeNSView(context: Context) -> DragOutView { DragOutView() }

    func updateNSView(_ view: DragOutView, context: Context) {
        view.files = files
        view.dragging = { [convert] in convert.isDraggingOut = $0 }
        handle?.view = view
    }

    static func dismantleNSView(_ view: DragOutView, coordinator: ()) { view.letGo() }
}

/// Turns a drag inside the panel into one of files: a held file being moved to another
/// place that leaves the panel instead. macOS only lets a view begin that.
@MainActor
final class DragOutHandle {
    fileprivate(set) weak var view: DragOutView?
    private(set) var file: URL?

    /// Looks at the file, to have it by the time the drag leaves the panel.
    func look(_ file: URL) {
        self.file = file
        view?.look()
    }

    /// False if there's nothing to take, or not yet: the next movement asks again.
    func take() -> Bool {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDragged else { return false }
        return view?.take(with: event) ?? false
    }
}

final class DragOutView: NSView, NSDraggingSource {
    /// What to take, looked up as the button goes down; empty if there's something to say first.
    var files: (() async -> [URL])?
    var dragging: ((Bool) -> Void)?

    private var start: CGPoint?
    private var ready: [URL] = []
    /// When they were looked at: holding the button down can go on for a while.
    private var readySince = Date.distantPast
    private var lookup: Task<Void, Never>?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // VoiceOver has Show in Finder.
    override func isAccessibilityElement() -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow
        look()
    }

    func look() {
        ready = []
        lookup?.cancel()
        lookup = Task { [weak self] in
            guard let found = await self?.files?(), !Task.isCancelled else { return }
            self?.ready = found
            self?.readySince = .now
        }
    }

    /// Begins with the first movement after the files have been looked at.
    override func mouseDragged(with event: NSEvent) {
        guard let start,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        _ = take(with: event)
    }

    func take(with event: NSEvent) -> Bool {
        guard !ready.isEmpty else { return false }
        guard abs(readySince.timeIntervalSinceNow) < 2 else {
            look()
            return false
        }
        let items = Self.items(for: ready, at: convert(event.locationInWindow, from: nil))
        letGo()
        dragging?(true)
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = items.count > 1 ? .pile : .none
        return true
    }

    override func mouseUp(with event: NSEvent) { letGo() }

    func letGo() {
        lookup?.cancel()
        (start, ready) = (nil, [])
    }

    /// One item for each file, in order, as Finder makes them.
    static func items(for urls: [URL], at point: CGPoint) -> [NSDraggingItem] {
        urls.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let shift = CGFloat(min(index, 4)) * 5
            item.setDraggingFrame(CGRect(x: point.x - 24 + shift, y: point.y - 24 - shift, width: 48, height: 48),
                                  contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
    }

    // Copies, like dragging out of Mail: the file stays where it is. Nothing else is ever
    // offered, so a held original can't be moved or put in the Bin this way.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging?(false)
    }
}
