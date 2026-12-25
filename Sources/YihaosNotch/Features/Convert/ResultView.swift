import SwiftUI

/// What a conversion made, ready to drag out, beside how it went and what to do with it.
struct ResultView: View {
    @Environment(ConvertService.self) private var convert
    let output: ConvertOutput
    /// Brought back from the tray.
    var isLast = false

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            ResultSummary(output: output)
                .frame(width: 220, alignment: .leading)
            Divider().overlay(Theme.hairline).padding(.vertical, 8)
            details
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: output.id) { convert.look(at: output) }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if isLast {
                    Text("Last conversion")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                }
                StatusLabel(output.report.title, needsLook: output.report.needsLook)
                    .font(.system(size: 14, weight: .semibold))
                Text(output.line)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                if let changes = output.changesText {
                    StatusLabel(changes, needsLook: true)
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !output.report.details.isEmpty {
                    MessageLines(lines: output.report.details)
                }
            }
            // Clear of the ✕.
            .padding(.trailing, 30)
            buttons
                .padding(.top, 2)
        }
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            if !output.available.isEmpty {
                Button("Show in Finder") { convert.showInFinder(output) }
                    .buttonStyle(PillButtonStyle(prominent: true))
            }
            if isLast {
                if convert.isHolding {
                    Button("Back to the files") { convert.showLast(false) }
                        .buttonStyle(PillButtonStyle())
                }
                Button("Dismiss") { convert.dismissLast() }
                    .buttonStyle(PillButtonStyle())
                    .help("Takes it out of the tray; the \(output.count > 1 ? "files stay" : "file stays") where \(output.count > 1 ? "they are" : "it is")")
            } else {
                afterwards
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private var afterwards: some View {
        if !convert.unconverted.isEmpty {
            let count = convert.unconverted.count
            Button("Retry") { convert.retryUnconverted() }
                .buttonStyle(PillButtonStyle())
                .help(count == 1 ? "Back to the file that wasn't converted" : "Back to the files that weren't converted")
        }
        Button("Undo") { convert.undo() }
            .buttonStyle(PillButtonStyle())
            .help(output.count > 1 ? "Moves the new files to the Bin; the originals stay"
                  : "Moves the new file to the Bin; the original stays")
        if output.urls.count == 1, let file = output.available.first, file.pathExtension.lowercased() == "txt" {
            CopyTextButton(file: file)
        }
    }
}

/// The files themselves: a picture of the first with how many there are, their names, and
/// what a drag takes. The whole of it can be dragged.
private struct ResultSummary: View {
    @Environment(ConvertService.self) private var convert
    let output: ConvertOutput

    var body: some View {
        FileSummary(urls: shown, size: output.size, caption: output.dragLabel)
            .contentShape(Rectangle())
            .overlay {
                if output.dragLabel != nil {
                    DragOutArea(output: output, convert: convert)
                }
            }
            .onHover { if $0 { convert.look(at: output) } }
            .help(output.available.map(\.lastPathComponent).joined(separator: "\n"))
            .accessibilityElement(children: .combine)
    }

    /// What's left to drag, or if that's nothing, what there was.
    private var shown: [URL] { output.available.isEmpty ? output.urls : output.available }
}

/// A green tick or an amber triangle, then the words, which say the same without the colour.
struct StatusLabel: View {
    let text: String
    let needsLook: Bool

    init(_ text: String, needsLook: Bool) {
        self.text = text
        self.needsLook = needsLook
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: needsLook ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(needsLook ? Theme.attention : Theme.charge)
                .accessibilityLabel(needsLook ? "Needs a look" : "Done")
            Text(text).foregroundStyle(Theme.primary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Every line, scrolling when there's no room for them all, so none is only in a tooltip.
struct MessageLines: View {
    let lines: [String]
    var height: CGFloat = 46

    var body: some View {
        ViewThatFits(in: .vertical) {
            list
            ScrollView(.vertical) { list.padding(.trailing, 12) }
                .scrollIndicators(.visible)
        }
        .frame(maxHeight: height, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Puts a text result on the clipboard: often all that's wanted of it.
private struct CopyTextButton: View {
    let file: URL
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy text") {
            Task {
                // The disk it was saved to may be slow.
                let text = await Task.detached { try? String(contentsOf: file, encoding: .utf8) }.value
                guard let text else { return }
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(text, forType: .string)
            }
        }
        .buttonStyle(PillButtonStyle())
    }
}
