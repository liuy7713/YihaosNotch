import AppKit
import PDFKit
import SwiftUI

/// A window with the page an answer's closest line is on, to read it where it stands. (Preview
/// can't be told which page to open at.)
@MainActor
final class PageWindowController: NSObject, NSWindowDelegate {
    static let shared = PageWindowController()

    private var window: NSWindow?
    private var file: URL?

    /// `contents` is the whole PDF, already seen to be the one the line was read from.
    func show(_ line: ClosestLine, in contents: Data) {
        close()
        guard let page = line.page, let pdf = PDFDocument(data: contents), !pdf.isLocked,
              let shown = pdf.page(at: page - 1) else { return NSSound.beep() }
        let window = Self.makeWindow(line, page: shown, of: pdf)
        window.delegate = self
        self.window = window
        file = line.file
        window.placeUnderNotch()
        DockPresence.shared.show(for: "page")
        window.makeKeyAndOrderFront(nil)
    }

    static func makeWindow(_ line: ClosestLine, page: PDFPage, of pdf: PDFDocument) -> NSWindow {
        let hosting = NSHostingController(rootView: PageView(line: line, page: page, pdf: pdf))
        // Sized here, once, as Settings is.
        hosting.sizingOptions = []
        let window = EscapeClosingWindow(contentViewController: hosting)
        window.title = line.place
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        let height = min(820, (NSScreen.main?.visibleFrame.height ?? 820) - 60)
        window.setContentSize(NSSize(width: 640, height: height))
        window.contentMinSize = NSSize(width: 360, height: 320)
        return window
    }

    func close() { window?.close() }

    /// Another file's page stays.
    func fileReplaced(_ replaced: URL) {
        if file == replaced { close() }
    }

    /// Lets go of the file and its memory.
    func windowWillClose(_ notification: Notification) {
        window = nil
        file = nil
        DockPresence.shared.hide(for: "page")
    }
}

private struct PageView: View {
    let line: ClosestLine
    let page: PDFPage
    let pdf: PDFDocument

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("The closest line in the file: “\(line.text)”")
                    .font(.system(size: 13))
                    .lineLimit(4)
                    .help(line.text)
                ForEach(line.notes, id: \.self) { note in
                    Text(note).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            PageOfPDF(line: line, page: page, pdf: pdf)
        }
    }
}

private struct PageOfPDF: NSViewRepresentable {
    let line: ClosestLine
    let page: PDFPage
    let pdf: PDFDocument

    func makeNSView(context: Context) -> OpeningPDFView {
        // Marked only when it's certain which words they are. A scan's aren't in the file.
        // (On this copy of the page in memory. The file isn't touched.)
        if !line.isFromScan, let words = page.string,
           let range = ClosestLine.range(of: line.text, in: words), let selection = page.selection(for: range),
           ClosestLine.isLine(line.text, selection.string) {
            for row in selection.selectionsByLine() {
                let mark = PDFAnnotation(bounds: row.bounds(for: page), forType: .highlight, withProperties: nil)
                mark.color = .systemYellow.withAlphaComponent(0.6)
                page.addAnnotation(mark)
            }
        }
        let view = OpeningPDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = pdf
        view.opensAt = page
        return view
    }

    func updateNSView(_ view: OpeningPDFView, context: Context) {}
}

/// Goes to its page once it has a size: before that, PDFKit has nowhere to scroll.
final class OpeningPDFView: PDFView {
    var opensAt: PDFPage?

    override func layout() {
        super.layout()
        guard let page = opensAt, bounds.height > 0, window != nil else { return }
        opensAt = nil
        layoutDocumentView()
        go(to: page)
    }
}
