import AppKit
import Observation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// Where converted files go (Settings › Converting).
enum SaveLocation: String, CaseIterable, Sendable {
    case downloads, original, folder
}

/// Files dropped on the notch, the formats they can become, and the conversion in
/// progress or just finished. Nothing happens until files are dropped.
@MainActor
@Observable
final class ConvertService {
    enum Phase: Equatable {
        case idle
        /// Files are being dragged over the panel.
        case hovering
        case choosing
        case converting(target: ConvertTarget, done: Int, total: Int, fraction: Double)
        case finished
        case failed(String)
        /// Dropped, but these files can't be converted (together, or at all); says why
        /// next to them.
        case refused(ConvertCatalog.Refusal)
    }

    /// More files than this go into one folder rather than loose into Downloads.
    nonisolated static let looseLimit = 5

    private(set) var phase: Phase = .idle
    private(set) var files: [URL] = []
    private(set) var targets: [ConvertTarget] = []
    private(set) var results: [URL] = []
    /// How many files the conversion made: more than `results` when they're in a folder.
    private(set) var convertedCount = 0
    /// While files that can't be converted together are dragged over: why.
    private(set) var refusal: ConvertCatalog.Refusal?
    /// The format offered first: the one last chosen for this kind of file.
    private(set) var preferred: ConvertTarget?
    /// Files were dragged in (or dropped) while a conversion was running.
    private(set) var busyDrop = false
    /// Where the results went, from where they are, to follow "Saved": "to
    /// Downloads", "next to the original", "to 2 folders".
    private(set) var savedDescription = ""
    /// A big batch, saved as one folder.
    private(set) var savedAsFolder = false
    /// Sizes of the dropped files, worked out once rather than on every redraw, and
    /// off the main thread (a big package or a slow disk takes a while); nil until then.
    private(set) var filesSize: Int64?
    /// Lines under the result, most important first: files that failed, what a file
    /// lost (its sound) or was made without (Word), and a fallback location.
    private(set) var notes: [String] = []
    private(set) var bytesBefore: Int64 = 0
    private(set) var bytesAfter: Int64 = 0
    /// Finished (or failed) while the panel was closed: shown when it next opens, then
    /// cleared.
    private(set) var unseen = false

    /// Called when a conversion ends: how many files it made, out of how many.
    var onFinish: ((_ made: Int, _ total: Int) -> Void)?

    var isConverting: Bool {
        if case .converting = phase { true } else { false }
    }

    /// Converting, or still moving what a Stop or Undo gave up to the Bin: an update's
    /// restart waits for both.
    var isWorking: Bool { isConverting || binning > 0 }

    /// Moves files to the Bin; tests pass a fake.
    typealias Recycler = @MainActor ([URL]) async throws -> Void
    /// Adds up the sizes of files and folders, off the main thread; tests pass a fake.
    typealias Sizer = @Sendable ([URL]) async -> Int64

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let recycle: Recycler
    @ObservationIgnored private let sizer: Sizer
    /// Counts drops (and clearing them), so a size worked out for one can't reach the next.
    @ObservationIgnored private var dropNumber = 0
    /// The conversion running, if any (tests wait for it).
    @ObservationIgnored private(set) var job: Task<Void, Never>?
    @ObservationIgnored private var panelIsOpen = false
    /// Counts conversions, so progress from one that ended can't reach the next.
    @ObservationIgnored private var jobNumber = 0
    /// Moves to the Bin under way.
    @ObservationIgnored private var binning = 0
    /// What each result was when it was saved, so Undo never bins a file that has
    /// since been replaced by another of the same name, or put in its folder.
    @ObservationIgnored private var saved: [SavedOutput] = []
    @ObservationIgnored private var beforeHover: (phase: Phase, files: [URL], targets: [ConvertTarget])?

    init(settings: AppSettings, recycle: @escaping Recycler = { _ = try await NSWorkspace.shared.recycle($0) },
         sizer: @escaping Sizer = { await ConvertService.measure($0) }) {
        self.settings = settings
        self.recycle = recycle
        self.sizer = sizer
    }

    /// Whether dropping these files would convert anything.
    func accepts(_ urls: [URL]) -> Bool {
        settings.convertDropEnabled && !isConverting && !urls.isEmpty && !ConvertCatalog.targets(for: urls).isEmpty
    }

    /// Whether the notch should react to these files: any files at all, so that ones it
    /// can't convert are still held and it says why (or that it's busy), rather than
    /// the drop silently doing nothing.
    func reacts(to urls: [URL]) -> Bool {
        settings.convertDropEnabled && !urls.isEmpty
    }

    // MARK: Dragging and dropping

    func hover(_ urls: [URL]) {
        guard reacts(to: urls) else { return }
        if isConverting {
            // "Drop them again when it's done" only makes sense for files it can convert.
            busyDrop = !ConvertCatalog.targets(for: urls).isEmpty
            return
        }
        if phase != .hovering { beforeHover = (phase, files, targets) }
        files = urls
        targets = ConvertCatalog.targets(for: urls)
        refusal = targets.isEmpty ? ConvertCatalog.refusal(for: urls) : nil
        phase = .hovering
    }

    /// The drag left without dropping: back to what was showing.
    func endHover() {
        if isConverting { busyDrop = false }
        guard phase == .hovering else { return }
        refusal = nil
        if let beforeHover {
            phase = beforeHover.phase
            files = beforeHover.files
            targets = beforeHover.targets
        } else {
            phase = .idle
        }
        beforeHover = nil
    }

    func stage(_ urls: [URL]) {
        guard reacts(to: urls) else {
            endHover()
            return
        }
        // Still busy: the message stays until this one finishes.
        if isConverting {
            busyDrop = !ConvertCatalog.targets(for: urls).isEmpty
            return
        }
        beforeHover = nil
        refusal = nil
        results = []
        convertedCount = 0
        notes = []
        unseen = false
        files = urls
        if !accepts(urls) {
            // Never the size of a folder, app or disk dropped by mistake: adding up
            // everything inside could take minutes.
            measureFiles(urls.filter { !ConvertCatalog.isFolder($0) && !Self.isPackage($0) })
            targets = []
            phase = .refused(ConvertCatalog.refusal(for: urls)
                             ?? .init(title: "Can't convert these", detail: "Drop them again in a moment."))
            log.info("refused \(urls.count) file(s)")
            return
        }
        measureFiles(urls)
        targets = ConvertCatalog.targets(for: urls)
        preferred = remembered(in: targets, for: urls)
        phase = .choosing
        log.info("staged \(urls.count) file(s)")
    }

    // MARK: Converting

    func convert(to target: ConvertTarget) {
        guard phase == .choosing || phase.isFailure, !files.isEmpty else { return }
        let files = self.files
        if let kind = files.first.flatMap(ConvertCatalog.kind(of:)) {
            UserDefaults.standard.set(target.rawValue, forKey: Self.lastChoiceKey(kind))
        }
        let options = Converters.Options(stripLocation: settings.convertStripLocation,
                                         useWord: settings.convertUseWord)
        let destination = settings.convertSaveLocation
        let folder = settings.convertFolder
        let combining = ConvertCatalog.combines(files, into: target)
        let total = combining ? 1 : files.count
        results = []
        convertedCount = 0
        savedDescription = ""
        savedAsFolder = false
        notes = []
        phase = .converting(target: target, done: 0, total: total, fraction: 0)
        jobNumber += 1
        let number = jobNumber

        // The service lives as long as the app, so holding it here is fine.
        job = Task { [sizer] in
            var outcome = await Self.run(files, to: target, combining: combining, options: options,
                                         destination: destination, folder: folder, sizer: sizer) { done, fraction in
                Task { @MainActor in
                    guard number == self.jobNumber, case .converting = self.phase else { return }
                    self.phase = .converting(target: target, done: done, total: total, fraction: fraction)
                }
            }
            // Stop pressed after the last check inside, as the results were placed or
            // measured: still a stop, and what was placed goes to the Bin.
            if Task.isCancelled { outcome.cancelled = true }
            self.finish(outcome)
        }
    }

    func stop() {
        job?.cancel()
    }

    /// Moves what was just made to the Bin (originals are never touched) and offers
    /// the formats again.
    func undo() {
        // Only what's still as this saved it: replaced since, or put in its folder, it stays.
        let made = saved.flatMap { $0.removable() }
        results = []
        saved = []
        convertedCount = 0
        notes = []
        phase = .choosing
        bin(made)
    }

    /// Moves what a conversion made to the Bin. If that fails while its files are
    /// still on show, says so: the new files are still there.
    private func bin(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let number = jobNumber
        let files = files
        binning += 1
        Task {
            defer { binning -= 1 }
            do {
                try await recycle(urls)
            } catch {
                log.error("moving results to the Bin failed: \(error.localizedDescription, privacy: .private)")
                guard number == jobNumber, phase == .choosing, self.files == files else { return }
                phase = .failed(urls.count > 1 ? "Couldn't move the new files to the Bin; they're where they were saved."
                                : "Couldn't move the new file to the Bin; it's where it was saved.")
            }
        }
    }

    func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting(results)
    }

    func dismiss() {
        guard !isConverting else { return }
        reset()
    }

    /// The panel closed: what was on show goes, unless it's still working or just
    /// finished out of sight.
    func panelClosed() {
        panelIsOpen = false
        // A drag that passed by: back to what was there, which may be a result that
        // hasn't been seen yet.
        if phase == .hovering { endHover() }
        guard !isConverting, !unseen else { return }
        reset()
    }

    func panelOpened() {
        panelIsOpen = true
        // Opened by a drag passing over: the result it covers still hasn't been seen.
        if phase != .hovering { unseen = false }
    }

    private func reset() {
        phase = .idle
        files = []
        targets = []
        results = []
        convertedCount = 0
        refusal = nil
        preferred = nil
        busyDrop = false
        savedDescription = ""
        savedAsFolder = false
        filesSize = nil
        dropNumber += 1
        saved = []
        notes = []
        beforeHover = nil
    }

    private func finish(_ outcome: Outcome) {
        job = nil
        busyDrop = false
        if outcome.cancelled {
            phase = .choosing
            bin(outcome.saved.flatMap { $0.removable() })
            // Stopped, then the panel closed before the last file let go.
            if !panelIsOpen { reset() }
            return
        }
        results = outcome.made
        saved = outcome.saved
        convertedCount = outcome.converted
        savedDescription = Self.savedDescription(of: outcome.made, from: outcome.sources)
        savedAsFolder = outcome.batch
        bytesBefore = outcome.bytesBefore
        bytesAfter = outcome.bytesAfter
        if outcome.made.isEmpty {
            phase = .failed(outcome.failures.first?.description ?? "Couldn't convert these.")
            // Kept for the next opening like a result, or the panel closing again (as
            // the Mac sleeps) would clear the reason and the formats to try again.
            unseen = !panelIsOpen
            onFinish?(0, max(outcome.failures.count, 1))
            return
        }
        notes = Self.summary(of: outcome)
        phase = .finished
        // Seen already if the panel is open; otherwise it waits for the next opening.
        unseen = !panelIsOpen
        onFinish?(outcome.converted, outcome.converted + outcome.failures.count)
    }

    // MARK: Helpers

    /// The format last chosen for this kind of file, when it's on offer; otherwise the
    /// first. The buttons keep their places; only the highlight moves.
    private func remembered(in targets: [ConvertTarget], for urls: [URL]) -> ConvertTarget? {
        guard let kind = urls.first.flatMap(ConvertCatalog.kind(of:)),
              let raw = UserDefaults.standard.string(forKey: Self.lastChoiceKey(kind)),
              let last = ConvertTarget(rawValue: raw), targets.contains(last)
        else { return targets.first }
        return last
    }

    private static func lastChoiceKey(_ kind: ConvertKind) -> String { "convertLastTarget.\(kind.rawValue)" }

    /// Works out `filesSize` for the drop just staged, and keeps it only if that drop
    /// is still the one on show.
    private func measureFiles(_ urls: [URL]) {
        filesSize = nil
        dropNumber += 1
        let number = dropNumber
        Task {
            let size = await sizer(urls)
            guard number == dropNumber else { return }
            filesSize = size
        }
    }

    /// Where results go, to follow "Saves": "to Downloads", "next to the original",
    /// "to Desktop".
    var destinationDescription: String {
        switch settings.convertSaveLocation {
        case .downloads: "to Downloads"
        case .original: files.count > 1 || convertedCount > 1 ? "next to the originals" : "next to the original"
        case .folder:
            settings.convertFolder.isEmpty ? "to Downloads"
                : "to \(FileManager.default.displayName(atPath: settings.convertFolder))"
        }
    }
}

private extension ConvertService.Phase {
    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }
}
