import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Takes the panel's body while files are being converted: the drop target, the
/// formats to choose from, progress, and the result.
struct ConvertPanel: View {
    @Environment(ConvertService.self) private var convert
    @Environment(AppSettings.self) private var settings
    @Environment(AskService.self) private var ask
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            switch convert.phase {
            case .choosing where asking, .failed where asking:
                if let file = convert.files.first { AskPanel(file: file) }
            case .idle, .hovering:
                DropTarget(description: ConvertCatalog.describe(convert.hovered), held: convert.joinable,
                           refusal: convert.refusal)
            case .refused(let refusal):
                HStack(alignment: .center, spacing: 24) {
                    FileSummary(urls: convert.files, size: convert.filesSize)
                        .frame(width: 220, alignment: .leading)
                    Divider().overlay(Theme.hairline).padding(.vertical, 8)
                    RefusalView(refusal: refusal, notice: convert.notice)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .choosing where convert.files.count > 1, .failed where convert.files.count > 1:
                HeldFilesView()
            case .choosing, .converting, .failed:
                HStack(alignment: .center, spacing: 24) {
                    FileSummary(urls: convert.files, size: convert.filesSize)
                        .frame(width: 220, alignment: .leading)
                    Divider().overlay(Theme.hairline).padding(.vertical, 8)
                    rightSide
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .finished:
                HStack(alignment: .center, spacing: 24) {
                    FileSummary(urls: convert.results, size: convert.bytesAfter, draggable: true)
                        .frame(width: 220, alignment: .leading)
                    Divider().overlay(Theme.hairline).padding(.vertical, 8)
                    FinishedView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if convert.phase != .hovering, !convert.isConverting {
                CloseButton(label: !convert.isHolding ? "Close" : convert.files.count > 1 ? "Take them all out" : "Take it out") {
                    convert.dismiss()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: convert.phase)
        .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: asking)
    }

    /// Not while something that happened to the file is waiting for an OK.
    private var asking: Bool { ask.phase != .closed && !convert.news.needsOK }

    @ViewBuilder
    private var rightSide: some View {
        switch convert.phase {
        case .converting(let target, let done, let total, let fraction):
            VStack(alignment: .leading, spacing: 10) {
                Text(target.progressTitle(from: convert.files.first.flatMap(ConvertCatalog.kind(of:))))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                ProgressBar(value: (Double(done) + min(max(fraction, 0), 1)) / Double(max(total, 1)))
                HStack {
                    let hint = firstTimeHint(target)
                    Text(convert.busyDrop ? "Still converting. Drop them again when it's done."
                         : hint ?? (total > 1 ? "\(min(done + 1, total)) of \(total)" : " "))
                        .font(.system(size: 11, weight: convert.busyDrop || hint != nil ? .regular : .medium)
                            .monospacedDigit())
                        .foregroundStyle(convert.busyDrop || hint != nil ? Theme.secondary : Theme.tertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Stop") { convert.stop() }
                        .buttonStyle(PillButtonStyle())
                }
            }
            .padding(.trailing, 30)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.primary)
                    .symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
                FormatChoices()
            }
            .padding(.trailing, 30)
        default:
            FormatChoices()
                .padding(.trailing, 30)
        }
    }

    /// The first time an app converts, macOS asks whether the notch may control it,
    /// and an Office app asks for access to its folder, maybe behind other windows:
    /// say so, or the notch just looks stuck.
    private func firstTimeHint(_ target: ConvertTarget) -> String? {
        if target == .text, !TextReading.hasWorked, convert.traits.samples.contains(where: {
            [.image, .pdf].contains(ConvertCatalog.kind(of: $0))
        }) { return "The first time can take half a minute." }
        guard let file = convert.files.first,
              let app = ConvertCatalog.app(for: file, to: target, useWord: settings.convertUseWord),
              !app.hasWorked
        else { return nil }
        return app.isOffice ? "\(app.name) may ask for access to a folder. Allow it."
            : "macOS may ask whether the notch can control \(app.name). Allow it."
    }
}

/// "Convert to" and a button per format; one click converts.
private struct FormatChoices: View {
    @Environment(ConvertService.self) private var convert
    @Environment(AskService.self) private var ask
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if convert.news.needsOK, let notice = convert.notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.primary)
                    .symbolRenderingMode(.multicolor)
                    .lineLimit(4)
                    .help(notice)
                AcknowledgeButton()
            } else {
                Text("Convert to")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                FormatButtons(targets: convert.targets.filter { !$0.isEdit })
                // With a second row, what went wrong takes the caption's room.
                if convert.phase == .choosing || !hasSecondRow || convert.notice != nil {
                    Text(convert.notice ?? caption)
                        .font(.system(size: 11))
                        .foregroundStyle(convert.notice == nil ? Theme.tertiary : Theme.secondary)
                        .lineLimit(3)
                }
            }
            if !convert.news.needsOK, !edits.isEmpty {
                Text("Or")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                FormatButtons(targets: edits)
            } else if !convert.news.needsOK, ask.isOffered {
                Text("Read it here")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                AskButtons()
            } else if convert.notice == nil, convert.phase == .choosing {
                Text("Drop more files to add them.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }

    private var caption: String { FormatCaption.text(convert: convert, settings: settings) }
    private var edits: [ConvertTarget] { convert.targets.filter(\.isEdit) }
    private var hasSecondRow: Bool { !edits.isEmpty || ask.isOffered }
}

/// A button for each of `targets`.
private struct FormatButtons: View {
    @Environment(ConvertService.self) private var convert
    let targets: [ConvertTarget]

    var body: some View {
        let combining = convert.mergesInOrder
        let fromVideo = convert.traits.allVideos
        HStack(spacing: 8) {
            ForEach(targets, id: \.self) { target in
                Button(target.label(combining: combining && target == .pdf, fromVideo: fromVideo)) {
                    convert.convert(to: target)
                }
                .buttonStyle(PillButtonStyle(prominent: target == convert.preferred))
            }
        }
        .fixedSize()
    }
}

/// Takes the place of the formats until the user has said OK to what happened to the
/// held files, so nothing is made from files that aren't the ones they dropped.
private struct AcknowledgeButton: View {
    @Environment(ConvertService.self) private var convert

    var body: some View {
        Button("OK") { convert.acknowledge() }
            .buttonStyle(PillButtonStyle(prominent: true))
            .accessibilityHint("Then the formats can be chosen")
    }
}

/// The formats under the strip of held files: the buttons, then where results go, what
/// went wrong, or why the last drop wasn't added.
struct FormatRow: View {
    @Environment(ConvertService.self) private var convert
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if convert.news.needsOK { AcknowledgeButton() } else { FormatButtons(targets: convert.targets) }
            Group {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .foregroundStyle(Theme.primary)
                } else {
                    Text(FormatCaption.text(convert: convert, settings: settings,
                                            short: convert.targets.contains(where: \.isEdit)))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .font(.system(size: 11))
            .lineLimit(3)
            .help(problem ?? FormatCaption.text(convert: convert, settings: settings))
        }
    }

    private var problem: String? {
        // Both: a failure mustn't hide that a file has gone.
        var lines = [convert.notice].compactMap { $0 }
        if case .failed(let message) = convert.phase { lines.insert(message, at: 0) }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}

/// Where results go, and which app makes them.
@MainActor
private enum FormatCaption {
    /// `short` is for beside a long row of buttons; pointing at it shows the rest.
    static func text(convert: ConvertService, settings: AppSettings, short: Bool = false) -> String {
        if convert.mergesInOrder, let first = convert.files.first {
            // The first file decides the PDF's name, and its place beside the originals.
            let pdf = ConvertService.mergedOutput(first: first, destination: settings.convertSaveLocation,
                                                  folder: settings.convertFolder)
            guard settings.convertSaveLocation == .original else {
                if short { return "Saves \(convert.destinationDescription). One PDF is “\(pdf.name)”." }
                return "Saves \(convert.destinationDescription). One PDF is named “\(pdf.name)”, with a number if that's taken."
            }
            let folder = FileManager.default.displayName(atPath: pdf.folder.path)
            if short { return "Saves next to the originals. One PDF goes in “\(folder)”." }
            return "One PDF goes in “\(folder)” as “\(pdf.name)”, or the next free number. Other formats go next to the originals."
        }
        var parts = ["Saves \(convert.destinationDescription)."]
        // Which app does the work: the first file of each kind decides.
        for file in convert.traits.samples {
            guard let kind = ConvertCatalog.kind(of: file), parts.count < 3 else { continue }
            let apps = convert.targets.map { ConvertCatalog.app(for: file, to: $0, useWord: settings.convertUseWord) }
            guard let app = apps.compactMap({ $0 }).first else { continue }
            // Every format needs the app, or only some (macOS makes the rest): "makes
            // the PDF", "makes the PDF and Word files".
            let made = zip(convert.targets, apps).filter { $0.1 != nil }.map { $0.0.label() }
            let sentence = if made.count == convert.targets.count {
                switch kind {
                case .presentation: "\(app.fullName) opens the slides to convert them."
                case .spreadsheet: "\(app.fullName) opens the spreadsheets to convert them."
                default: "\(app.fullName) opens the documents to convert them."
                }
            } else if made.count == 1 {
                "\(app.fullName) makes the \(made[0])."
            } else {
                "\(app.fullName) makes the \(made.joined(separator: " and ")) files."
            }
            parts.append(sentence)
        }
        return parts.joined(separator: " ")
    }
}

/// Why the files that were dropped can't be converted, next to them.
private struct RefusalView: View {
    @Environment(ConvertService.self) private var convert
    let refusal: ConvertCatalog.Refusal
    /// What happened to files held before these.
    var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(refusal.title, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .symbolRenderingMode(.multicolor)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(refusal.detail)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            // Not when it's these files that went.
            if let notice, !notice.hasPrefix(refusal.title) {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                    .help(notice)
            }
            if convert.news.needsOK { AcknowledgeButton() }
        }
        .padding(.trailing, 30)
        .accessibilityElement(children: .contain)
    }
}

private struct FinishedView: View {
    @Environment(ConvertService.self) private var convert

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .labelStyle(TintedIconLabelStyle(tint: Theme.charge))
            Text(detail)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.secondary)
            if !convert.notes.isEmpty {
                // Two lines fit; all of them show on hover and are read out in full.
                Text(convert.notes.joined(separator: " "))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(2)
                    .help(convert.notes.joined(separator: "\n"))
                    .accessibilityLabel(convert.notes.joined(separator: "\n"))
            }
            HStack(spacing: 8) {
                Button("Show in Finder") { convert.showInFinder() }
                    .buttonStyle(PillButtonStyle(prominent: true))
                Button("Undo") { convert.undo() }
                    .buttonStyle(PillButtonStyle())
                    .help(convert.convertedCount > 1 ? "Moves the new files to the Bin; the originals stay"
                          : "Moves the new file to the Bin; the original stays")
                if convert.results.count == 1, let file = convert.results.first,
                   file.pathExtension.lowercased() == "txt" {
                    CopyTextButton(file: file)
                }
            }
            .padding(.top, 2)
        }
        .padding(.trailing, 30)
    }

    private var title: String {
        "Saved \(convert.savedDescription)"
    }

    private var detail: String {
        let after = ByteCountFormatter.string(fromByteCount: convert.bytesAfter, countStyle: .file)
        let before = ByteCountFormatter.string(fromByteCount: convert.bytesBefore, countStyle: .file)
        let count = convert.convertedCount
        if convert.savedAsFolder, let folder = convert.results.first {
            return "\(count) \(count == 1 ? "file" : "files") in “\(folder.lastPathComponent)”, \(after) (was \(before))"
        }
        return count > 1 ? "\(count) files, \(after) (was \(before))" : "\(after) (was \(before))"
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

/// The dashed well shown while files are dragged over the panel, or, for files that
/// can't be converted together, why not.
private struct DropTarget: View {
    let description: String
    /// What these would be added to.
    var held: [URL] = []
    var refusal: ConvertCatalog.Refusal?

    private var detail: String {
        guard !held.isEmpty, !description.isEmpty else { return description }
        return "\(description), after the \(held.count == 1 ? "file" : "\(held.count) files") already here"
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(Theme.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.fill))
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: refusal == nil ? "arrow.down.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Theme.primary)
                        .symbolRenderingMode(refusal == nil ? .monochrome : .multicolor)
                    Text(refusal?.title ?? (held.isEmpty ? "Drop to convert" : "Drop to add"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .truncationMode(.middle)
                        .padding(.horizontal, 40)
                    if let detail = refusal?.detail {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    } else if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 40)
                    }
                }
            }
            .accessibilityElement(children: .combine)
    }
}

/// A thumbnail of the first file (with a count for more), its name, and its type and size.
private struct FileSummary: View {
    let urls: [URL]
    /// nil while it's being worked out.
    let size: Int64?
    var draggable = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                if let first = urls.first {
                    FileThumbnail(url: first, size: 72)
                        .modifier(DragOut(url: draggable ? first : nil))
                }
                if urls.count > 1 {
                    Text("\(urls.count)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.primary))
                        .offset(x: 6, y: 4)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(urls.count > 1 ? ConvertCatalog.describe(urls) : urls.first?.lastPathComponent ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
                if draggable, urls.count == 1 {
                    Text("Drag it anywhere")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
    }

    private var detail: String {
        // A space keeps the line's height while the size is worked out.
        let size = self.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        guard urls.count == 1, let url = urls.first,
              let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey]),
              let name = values.contentType?.localizedDescription
        else { return size ?? " " }
        // A folder or app that was refused isn't sized (see `stage`).
        guard let size, values.isDirectory != true || self.size != 0 else { return name }
        return "\(name) · \(size)"
    }
}

/// Lets a result be dragged straight into Mail, Messages or a browser's upload box.
private struct DragOut: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        if let url {
            content.onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        } else {
            content
        }
    }
}

struct FileThumbnail: View {
    let url: URL
    let size: CGFloat

    /// Changes when another file takes its place, so the picture is made again.
    private struct Subject: Equatable {
        let url: URL
        let replacement: FileIdentity?
    }

    @Environment(ConvertService.self) private var convert
    @State private var image: NSImage?
    /// The file `image` is of.
    @State private var pictured: URL?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .task(id: subject) {
            // Another file's picture is worse than none. (Saying OK to a replacement leaves
            // the one that's just been made of it.)
            if pictured != url || subject.replacement != nil { image = nil }
            pictured = url
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                                       scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                       representationTypes: .thumbnail)
            let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
            // Too late: it's of what was there before.
            guard !Task.isCancelled else { return }
            image = made
        }
        .accessibilityHidden(true)
    }

    private var subject: Subject {
        Subject(url: url, replacement: convert.news.replaced[url] ?? convert.news.unverified[url])
    }
}

struct ProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fillStrong)
                Capsule()
                    .fill(Theme.primary)
                    .frame(width: max(6, geometry.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 5)
        .animation(.easeOut(duration: 0.25), value: value)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((min(max(value, 0), 1) * 100).rounded())) percent")
    }
}

struct CloseButton: View {
    var label = "Close"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight(cornerRadius: 11)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The panel's text buttons: a soft capsule, brighter for the main choice. With
/// Reduce Motion a press only dims, as `PressableStyle`.
struct PillButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Pill(label: configuration.label, isPressed: configuration.isPressed, prominent: prominent)
    }

    private struct Pill: View {
        let label: Configuration.Label
        let isPressed: Bool
        let prominent: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(prominent ? Color.black : Theme.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(prominent ? Theme.primary : Theme.fillStrong))
                .contentShape(Capsule())
                .scaleEffect(isPressed && !reduceMotion ? 0.94 : 1)
                .opacity(isPressed ? 0.75 : 1)
                .animation(reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.2, dampingFraction: 0.7),
                           value: isPressed)
        }
    }
}

private struct TintedIconLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

/// Accepts files dragged onto the open panel. The drag pasteboard can be read while the
/// drag is still in the air, so the well can say before the drop whether they convert.
struct ConvertDropDelegate: DropDelegate {
    let convert: ConvertService

    private var urls: [URL] {
        NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// A result dragged out of the panel and back over it isn't a new drop.
    private var isOwnResult: Bool {
        let urls = urls
        return !urls.isEmpty && urls.allSatisfy(convert.results.contains)
    }

    func validateDrop(info: DropInfo) -> Bool {
        !isOwnResult && convert.reacts(to: urls)
    }

    func dropEntered(info: DropInfo) {
        guard !isOwnResult else { return }
        convert.hover(urls)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        convert.endHover()
    }

    func performDrop(info: DropInfo) -> Bool {
        let urls = urls
        guard convert.reacts(to: urls) else { return false }
        convert.stage(urls)
        return true
    }
}
