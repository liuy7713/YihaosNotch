import AppKit
import SwiftUI

/// Lies over a result or a held file so it can be dragged straight into Mail, Messages, a
/// folder or a browser's upload box: every file it stands for, each an item of its own.
/// (SwiftUI's `onDrag` can only offer one.)
struct DragOutArea: NSViewRepresentable {
    let convert: ConvertService
    /// For a drag that begins as something else (see `DragOutHandle`).
    var handle: DragOutHandle?
    let files: @MainActor () async -> [URL]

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

    /// The pointer has left the panel with this file. `began` once macOS has taken it.
    func leave(with file: URL, began: @escaping () -> Void) {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDragged else { return }
        self.file = file
        view?.leave(with: event, began: began)
    }

    /// It's back, or was let go.
    func stay() { view?.letGo() }
}

final class DragOutView: NSView, NSDraggingSource {
    /// What to take; empty if there's something to say first.
    var files: (@MainActor () async -> [URL])?
    var dragging: ((Bool) -> Void)?
    /// Hands the files to macOS. Tests only note it.
    lazy var begin: ([URL], NSEvent) -> Void = { [unowned self] in beginSession(of: $0, with: $1) }

    private var start: CGPoint?
    /// The latest movement: the drag begins where the pointer is by then.
    private var movement: NSEvent?
    private(set) var lookup: Task<Void, Never>?
    /// Itself while macOS has the files, so that it hears the end even if the panel shows
    /// something else by then: `dragging` would stay true otherwise.
    private var untilEnded: DragOutView?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // VoiceOver has Show in Finder.
    override func isAccessibilityElement() -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        letGo()
        start = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        leave(with: event)
    }

    /// Looks at the files, off the main thread, and begins as soon as that's done, if they're
    /// still being dragged. Not from an earlier look, such as when the button went down:
    /// another file could have taken the place of one since.
    func leave(with event: NSEvent, began: (() -> Void)? = nil) {
        movement = event
        guard lookup == nil else { return }
        lookup = Task { [weak self] in
            guard let files = self?.files else { return }
            let found = await files()
            guard !Task.isCancelled, !found.isEmpty, let self, let movement else { return }
            letGo()
            began?()
            begin(found, movement)
        }
    }

    override func mouseUp(with event: NSEvent) { letGo() }

    func letGo() {
        lookup?.cancel()
        (start, movement, lookup) = (nil, nil, nil)
    }

    private func beginSession(of urls: [URL], with event: NSEvent) {
        guard window != nil else { return }
        let items = Self.items(for: urls, at: convert(event.locationInWindow, from: nil))
        untilEnded = self
        dragging?(true)
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = items.count > 1 ? .pile : .none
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
        untilEnded = nil
    }
}
