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
            if let last = showingLast {
                ResultView(output: last, isLast: true)
            } else {
                current
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: convert.phase.step)
        .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: asking)
        .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: picking)
        .animation(Theme.swapAnimation(reduceMotion: reduceMotion), value: convert.showingLast)
    }

    /// Files dragged over it get their drop target.
    private var showingLast: ConvertOutput? {
        convert.showingLast && convert.phase != .hovering ? convert.last : nil
    }

    @ViewBuilder
    private var current: some View {
        switch convert.phase {
        case .choosing where picking, .failed where picking:
            if let file = convert.files.first { PagePanel(file: file) }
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
                HeldSummary()
                    .frame(width: 220, alignment: .leading)
                Divider().overlay(Theme.hairline).padding(.vertical, 8)
                rightSide
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .finished:
            if let output = convert.output { ResultView(output: output) }
        }
        if convert.phase != .hovering, !convert.isConverting {
            HStack(spacing: 4) {
                if convert.last != nil, !asking, !picking {
                    Button("Last conversion") { convert.showLast(true) }
                        .buttonStyle(QuietButtonStyle())
                        .help("Drag it again, or show it in Finder")
                }
                CloseButton(label: !convert.isHolding ? "Close" : convert.files.count > 1 ? "Take them all out" : "Take it out") {
                    convert.dismiss()
                }
            }
        }
    }

    /// Not while something that happened to the file is waiting for an OK.
    private var asking: Bool { ask.phase != .closed && !convert.news.needsOK }

    private var picking: Bool { convert.picker.isOpen && !convert.news.needsOK }

    @ViewBuilder
    private var rightSide: some View {
        switch convert.phase {
        case .converting(let target, let done, let total, let fraction):
            VStack(alignment: .leading, spacing: 10) {
                Text(target.progressTitle(from: convert.files.first.flatMap(ConvertCatalog.kind(of:))))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                ConvertBar(value: (Double(done) + min(max(fraction, 0), 1)) / Double(max(total, 1)))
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
                StatusLabel(message, needsLook: true)
                    .font(.system(size: 13, weight: .medium))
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
        guard let app = convert.traits.samples.lazy
            .compactMap({ ConvertCatalog.app(for: $0, to: target, useWord: settings.convertUseWord) })
            .first(where: { !$0.hasWorked })
        else { return nil }
        return app.isOffice ? "\(app.name) may ask for access to a folder. Allow it."
            : "macOS may ask whether the notch can control \(app.name). Allow it."
    }
}

/// The one file being held. It can be dragged out again; the notch keeps holding it.
private struct HeldSummary: View {
    @Environment(ConvertService.self) private var convert

    var body: some View {
        let summary = FileSummary(urls: convert.files, size: convert.filesSize)
        if convert.canDragHeldOut, let file = convert.files.first {
            summary
                .contentShape(Rectangle())
                .overlay { DragOutArea(convert: convert) { await convert.heldToDrag(file) } }
                .help("Drag it out to put a copy somewhere else")
        } else {
            summary
        }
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
                StatusLabel(notice, needsLook: true)
                    .font(.system(size: 12))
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
            } else if !convert.news.needsOK, ask.isOffered || convert.canPickPages {
                Text(convert.canPickPages ? "Or" : "Read it here")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                HStack(spacing: 8) {
                    if convert.canPickPages {
                        Button(ConvertTarget.somePages.label()) { convert.pickPages() }
                            .buttonStyle(PillButtonStyle())
                            .help("Makes a new PDF of the pages you choose")
                    }
                    if ask.isOffered { AskButtons() }
                }
                .fixedSize()
            } else if convert.notice == nil, convert.phase == .choosing {
                Text("Drop more files to add them.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }

    private var caption: String { FormatCaption.text(convert: convert, settings: settings) }
    private var edits: [ConvertTarget] { convert.targets.filter(\.isEdit) }
    private var hasSecondRow: Bool { !edits.isEmpty || ask.isOffered || convert.canPickPages }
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
                    // All of it, however long: scrolling when it doesn't fit.
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.attention)
                            .accessibilityLabel("Needs a look")
                        MessageLines(lines: problem)
                    }
                } else {
                    Text(FormatCaption.text(convert: convert, settings: settings,
                                            short: convert.targets.contains(where: \.isEdit)))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .font(.system(size: 11))
            .lineLimit(problem == nil ? 3 : nil)
            .help(problem?.joined(separator: " ") ?? FormatCaption.text(convert: convert, settings: settings))
        }
    }

    private var problem: [String]? {
        // Both: a failure mustn't hide that a file has gone.
        var lines = [convert.notice].compactMap { $0 }
        if case .failed(let message) = convert.phase { lines.insert(message, at: 0) }
        return lines.isEmpty ? nil : lines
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
        // Which app does the work.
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
            if !parts.contains(sentence) { parts.append(sentence) }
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
            StatusLabel(refusal.title, needsLook: true)
                .font(.system(size: 14, weight: .semibold))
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
                        .foregroundStyle(refusal == nil ? Theme.primary : Theme.attention)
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
struct FileSummary: View {
    let urls: [URL]
    /// nil while it's being worked out.
    let size: Int64?
    /// A line under the size.
    var caption: String?

    var body: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                if let first = urls.first {
                    FileThumbnail(url: first, size: 72)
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
                if let caption {
                    Text(caption)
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
    /// How far it's got; nil while that isn't known.
    let value: Double?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fillStrong)
                if let value {
                    Capsule()
                        .fill(Theme.primary)
                        .frame(width: max(6, geometry.size.width * min(max(value, 0), 1)))
                } else {
                    WorkingBar()
                }
            }
        }
        .frame(height: 5)
        .animation(.easeOut(duration: 0.25), value: value)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(value.map { "\(Int((min(max($0, 0), 1) * 100).rounded())) percent" } ?? "Working")
    }
}

/// A piece of the bar going to and fro, or with Reduce Motion all of it, dimmed and still.
private struct WorkingBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Capsule().fill(Theme.primary).opacity(0.4)
        } else {
            WorkingBarLayerView(color: NSColor(Theme.primary))
        }
    }
}

/// Moved by Core Animation, as an agent's ring is turned: drawn by SwiftUI, each step of it
/// redraws the whole panel, just when the Mac is busy converting.
private struct WorkingBarLayerView: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> WorkingBarNSView { WorkingBarNSView() }

    func updateNSView(_ view: WorkingBarNSView, context: Context) { view.piece.backgroundColor = color.cgColor }
}

final class WorkingBarNSView: NSView {
    static let animationKey = "to and fro"

    let piece = CALayer()

    init() {
        super.init(frame: .zero)
        // Layer-hosting: we own the layer tree.
        layer = CALayer()
        wantsLayer = true
        layer?.addSublayer(piece)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// SwiftUI gives it its size once it's in the panel.
    override func setFrameSize(_ size: NSSize) {
        let isNew = size != frame.size
        super.setFrameSize(size)
        guard isNew, size.width > 0 else { return }
        let width = size.width * 0.3
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        piece.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
        piece.cornerRadius = size.height / 2
        CATransaction.commit()

        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = width / 2
        move.toValue = size.width - width / 2
        move.duration = 0.9
        move.autoreverses = true
        move.repeatCount = .infinity
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        piece.add(move, forKey: Self.animationKey)
    }
}

/// How far a conversion has got. Some formats can't say before they're done: with nothing
/// to go by after half a second, it only shows that it's working.
private struct ConvertBar: View {
    let value: Double
    @State private var isUnknown = false

    var body: some View {
        ProgressBar(value: isUnknown && value <= 0 ? nil : value)
            .task(id: value <= 0) {
                isUnknown = false
                guard value <= 0, (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
                isUnknown = true
            }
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

/// Words to click that don't ask to be: beside something, or under it.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .contentShape(Capsule())
            .hoverHighlight(cornerRadius: 11)
            .opacity(configuration.isPressed ? 0.7 : 1)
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

    // (A result dragged out of the panel and back over it isn't a new drop: `reacts` says so.)
    func validateDrop(info: DropInfo) -> Bool {
        convert.reacts(to: urls)
    }

    func dropEntered(info: DropInfo) {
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
