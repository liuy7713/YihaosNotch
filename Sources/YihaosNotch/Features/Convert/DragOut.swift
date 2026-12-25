import AppKit
import SwiftUI

/// Lies over a result so it can be dragged straight into Mail, Messages, a folder or a
/// browser's upload box: every file it stands for, each an item of its own. (SwiftUI's
/// `onDrag` can only offer one.)
struct DragOutArea: NSViewRepresentable {
    let output: ConvertOutput
    let convert: ConvertService

    func makeNSView(context: Context) -> DragOutView { DragOutView() }

    func updateNSView(_ view: DragOutView, context: Context) {
        view.files = { [convert, id = output.id] in await convert.filesToDrag(id) }
        view.dragging = { [convert] in convert.isDraggingOut = $0 }
    }

    static func dismantleNSView(_ view: DragOutView, coordinator: ()) { view.letGo() }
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

    private func look() {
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
        guard let start, !ready.isEmpty,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        guard abs(readySince.timeIntervalSinceNow) < 2 else { return look() }
        let items = Self.items(for: ready, at: convert(event.locationInWindow, from: nil))
        letGo()
        dragging?(true)
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = items.count > 1 ? .pile : .none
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

    // Copies, like dragging out of Mail: the file stays where it was saved.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging?(false)
    }
}
