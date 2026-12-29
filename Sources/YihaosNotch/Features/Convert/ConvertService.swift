import AppKit
import Observation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// Where converted files go (Settings › Converting).
enum SaveLocation: String, CaseIterable, Sendable {
    case downloads, original, folder
}

/// Files dropped on the notch, the formats they can become, and the conversion in
/// progress or just finished. Nothing happens until files are dropped. They're held
/// until they're converted or taken out, so more can be fetched from other folders;
/// their order is the order they're merged in.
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

        /// The same however far a conversion has got: for what follows only one thing giving
        /// way to another, not each bit of progress.
        var step: Phase {
            guard case .converting(let target, _, let total, _) = self else { return self }
            return .converting(target: target, done: 0, total: total, fraction: 0)
        }
    }

    /// More files than this go into one folder rather than loose into Downloads.
    nonisolated static let looseLimit = 5

    private(set) var phase: Phase = .idle
    /// What's held, in merging order.
    private(set) var files: [URL] = [] {
        didSet { if files != oldValue { onFilesChanged?(files) } }
    }
    /// Files being dragged over the panel, not dropped yet.
    private(set) var hovered: [URL] = []
    /// Held, but out of the way: the open panel shows its usual cards until the
    /// header's tray is clicked or more files arrive.
    private(set) var tucked = false
    /// What to say under the held files: what has happened to them since they were
    /// dropped, and why the last drop wasn't added.
    var notice: String? {
        let lines = [newsText, leftover, dropNotice].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
    /// Kept while nothing in it changes: the panel asks several times whenever it's drawn.
    private var newsText: String? {
        if let said, said.news == news, said.files == files { return said.text }
        let text = news.text(among: files)
        said = (news, files, text)
        return text
    }
    @ObservationIgnored private var said: (news: HeldNews, files: [URL], text: String?)?
    private(set) var news = HeldNews() {
        // As soon as it's known, and again once it's been agreed to.
        didSet { if news != oldValue, news.hasChanged || oldValue.hasChanged { onFilesReplaced?() } }
    }
    private var dropNotice: String?
    /// The Bin refused what a stopped conversion had saved, when something newer was on show
    /// already: said beside that, until the panel closes.
    private(set) var leftover: String?
    private(set) var traits = HeldTraits()
    /// The box for choosing some of a PDF's pages.
    let picker: PagePicker
    /// Files of a finished conversion that couldn't be converted: held again once its
    /// result goes, to try again.
    private(set) var unconverted: [URL] = []
    /// Which of the files held, or held again once the result goes, still need another try: they
    /// couldn't be converted. Also those that have gone since, until that has been read. Trying
    /// again changes nothing here until it has ended, so Stop leaves it as it was.
    private var needRetry: Set<URL> = []
    /// The last drop joined files already held: the strip scrolls to the new ones.
    @ObservationIgnored private var joinedLast = false
    /// How far the strip is scrolled, for when it comes back.
    @ObservationIgnored var stripOffset: CGFloat = 0
    /// A held file is being dragged to another place, so the panel stays open.
    var isReordering = false
    private(set) var targets: [ConvertTarget] = []
    /// What the conversion on show made.
    private(set) var output: ConvertOutput?
    /// The same, as files; none unless one has just finished.
    var results: [URL] { output?.urls ?? [] }
    /// The last result, for a while after its view has gone: so a drag that went wrong, or
    /// one more thing to attach it to, doesn't mean finding it in Finder.
    private(set) var last: ConvertOutput?
    /// The tray is open on it.
    private(set) var showingLast = false
    /// How long after it was first seen it's kept.
    nonisolated static let lastKept: TimeInterval = 5 * 60
    /// A result or a held file is being dragged out, so the panel stays open and doesn't take it back in.
    var isDraggingOut = false
    /// While files that can't be converted together are dragged over: why.
    private(set) var refusal: ConvertCatalog.Refusal?
    /// The format offered first: the one last chosen for this kind of file.
    private(set) var preferred: ConvertTarget?
    /// Files were dragged in (or dropped) while a conversion was running.
    private(set) var busyDrop = false
    /// Sizes of the dropped files, worked out once rather than on every redraw, and
    /// off the main thread (a big package or a slow disk takes a while); nil until then.
    private(set) var filesSize: Int64?
    /// Finished (or failed) while the panel was closed: shown when it next opens, then
    /// cleared.
    private(set) var unseen = false

    /// Called when other files are held, or none.
    @ObservationIgnored var onFilesChanged: (([URL]) -> Void)?
    /// Called when a held file isn't the one it was, or was dropped again.
    @ObservationIgnored var onFilesReplaced: (() -> Void)?
    /// Called when a conversion ends: how many files it made, out of how many, and
    /// whether what it made isn't quite what was asked for.
    var onFinish: ((_ made: Int, _ total: Int, _ needsLook: Bool) -> Void)?

    var isConverting: Bool {
        if case .converting = phase { true } else { false }
    }

    /// Converting, ending a conversion that was stopped, or still moving what a Stop or Undo
    /// gave up to the Bin: an update's restart waits for all of them.
    var isWorking: Bool { isConverting || !left.isEmpty || apps.isBusy || binning > 0 }
    /// The same, as Settings says it.
    var holdsRestart: UpdateService.Hold? {
        if isConverting { return .conversion }
        if isWorking { return .cleanup }
        // The restart would take the only list of what's still to be converted with it.
        if !needRetry.isDisjoint(with: isHolding ? files : unconverted) { return .failedFiles }
        return hasSomethingToSay ? .message : nil
    }
    /// What went wrong, and nobody may have read yet. After a clean success there's nothing.
    private var hasSomethingToSay: Bool {
        if leftover != nil || underlying.isFailure || !needRetry.isDisjoint(with: news.gone) { return true }
        return underlying == .finished && output?.report.needsLook == true
    }

    /// Moves files to the Bin, off the main thread; tests pass a fake.
    typealias Recycler = @Sendable ([URL]) async throws -> Void
    /// Adds up the sizes of files and folders, off the main thread; tests pass a fake.
    typealias Sizer = @Sendable ([URL]) async -> Int64
    /// Converts one file into a folder of the job's own; tests pass one that can't be stopped.
    typealias Converter = @Sendable (URL, ConvertTarget, Converters.Options, _ into: URL, @escaping Converters.Progress)
        async throws -> (url: URL, note: ConvertNote?)
    nonisolated static let liveConverter: Converter = {
        try await Converters.convert($0, to: $1, options: $2, into: $3, progress: $4)
    }
    /// Puts what was made where it goes, off the main thread; tests put something else in its
    /// place right after.
    typealias Placer = @Sendable (_ made: URL, _ original: URL, SaveLocation, _ folder: String) throws -> Placed
    nonisolated static let livePlacer: Placer = { try place($0, beside: $1, destination: $2, folder: $3) }
    /// Looks at the held files on disk, off the main thread; tests pass a fake.
    typealias Checker = @Sendable ([URL], [URL: FileIdentity]) async -> HeldCheck
    /// Looks at what has happened to a result, off the main thread; tests pass a slow one.
    typealias Looker = @Sendable (ConvertOutput) async -> ConvertOutput.Changes

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let recycle: Recycler
    @ObservationIgnored private let sizer: Sizer
    @ObservationIgnored private let converter: Converter
    @ObservationIgnored private let placer: Placer
    @ObservationIgnored private let checker: Checker
    @ObservationIgnored private let looker: Looker
    /// Counts looks at results, so a slow one can't take back what a later one found.
    @ObservationIgnored private var looks = 0
    @ObservationIgnored private var lastLook = 0
    /// Counts drops (and clearing them), so a size worked out for one can't reach the next.
    @ObservationIgnored private var dropNumber = 0
    /// The conversion running, if any (tests wait for it).
    @ObservationIgnored private(set) var job: Task<Void, Never>?
    @ObservationIgnored private var panelIsOpen = false
    /// The open panel shows something else over what's here, so a result isn't seen yet.
    @ObservationIgnored var isCovered = false {
        didSet { if oldValue, !isCovered, panelIsOpen { noteSeen() } }
    }
    /// Counts conversions, so progress from one that ended can't reach the next.
    @ObservationIgnored private var jobNumber = 0
    /// Conversions that were stopped but haven't ended, by their numbers: not everything can
    /// be interrupted. They go on out of sight, and nothing they make is kept.
    @ObservationIgnored private var left: [Int: (target: ConvertTarget, job: Task<Void, Never>)] = [:]
    /// The apps conversions use, and are still putting in order after one was stopped or failed.
    @ObservationIgnored private let apps = AppUse.current
    /// Moves to the Bin under way.
    @ObservationIgnored private var binning = 0
    @ObservationIgnored private var beforeHover: Phase?
    /// Files were dropped since the panel last closed.
    @ObservationIgnored private var justDropped = false
    /// The drop each file came with, which knows what it was then. A removed file must never
    /// delay an unrelated drop.
    @ObservationIgnored private var baselines: [URL: DropLook] = [:]
    /// The lookups for the last drop, started as it landed. They're kept apart until its
    /// files are held, which for ones turned away at first can be a while later.
    @ObservationIgnored private var arrivals: [URL: DropLook] = [:]
    /// A replacement the user has accepted takes precedence over the first lookup.
    @ObservationIgnored private var accepted: [URL: FileIdentity] = [:]
    /// Files that weren't dragged out because of another number: replaced, as far as the panel
    /// says, until the user has said OK.
    @ObservationIgnored private var doubted: Set<URL> = []
    /// Before the writer starts, Stop can return immediately even if a drive is asleep.
    @ObservationIgnored private var checkingInputs = false
    /// The look at the held files under way, if any (tests wait for it); a newer one
    /// takes over from it.
    @ObservationIgnored private(set) var check: Task<Void, Never>?
    @ObservationIgnored private var checkNumber = 0
    /// The last drop, if it didn't fit with what was held. Should that turn out to have
    /// gone, it gets another go.
    @ObservationIgnored private var turnedAway: [URL] = []
    @ObservationIgnored private var sizing: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(settings: AppSettings, recycle: @escaping Recycler = { _ = try await NSWorkspace.shared.recycle($0) },
         sizer: @escaping Sizer = { await ConvertService.measure($0) },
         converter: @escaping Converter = ConvertService.liveConverter,
         placer: @escaping Placer = ConvertService.livePlacer,
         checker: @escaping Checker = { await HeldCheck.run($0, known: $1) },
         picker: PagePicker = PagePicker(),
         looker: @escaping Looker = { await ConvertOutput.look(at: $0) },
         now: @escaping () -> Date = { .now }) {
        self.settings = settings
        self.picker = picker
        self.recycle = recycle
        self.sizer = sizer
        self.converter = converter
        self.placer = placer
        self.checker = checker
        self.looker = looker
        self.now = now
    }

    /// Whether dropping these files would convert anything.
    func accepts(_ urls: [URL]) -> Bool {
        settings.convertDropEnabled && !isConverting && !urls.isEmpty && !ConvertCatalog.targets(for: urls).isEmpty
    }

    /// Whether the notch should react to these files: any files at all, so that ones it
    /// can't convert are still held and it says why (or that it's busy), rather than
    /// the drop silently doing nothing.
    func reacts(to urls: [URL]) -> Bool {
        settings.convertDropEnabled && !urls.isEmpty && !isDraggingOut
    }

    /// Files are waiting to be converted, whether or not the panel is open. True too
    /// while more are dragged over them.
    var isHolding: Bool {
        guard !files.isEmpty else { return false }
        return switch underlying {
        case .choosing, .failed: true
        default: false
        }
    }

    /// What's showing, or was before files were dragged over it.
    private var underlying: Phase { phase == .hovering ? beforeHover ?? .idle : phase }

    /// What a drop now would be added to: the held files, or those a finished conversion
    /// couldn't convert.
    var joinable: [URL] {
        if isHolding { return files }
        return underlying == .finished ? unconverted : []
    }

    /// The held files can become one PDF, so their order matters.
    var mergesInOrder: Bool { traits.merges }

    // MARK: Dragging and dropping

    func hover(_ urls: [URL]) {
        guard reacts(to: urls) else { return }
        if isConverting {
            // "Drop them again when it's done" only makes sense for files it can convert.
            busyDrop = !ConvertCatalog.targets(for: urls).isEmpty
            return
        }
        if phase != .hovering { beforeHover = phase }
        hovered = urls
        refusal = hoverRefusal
        phase = .hovering
        // So that what's held is up to date by the time these are dropped.
        checkHeld()
    }

    private var hoverRefusal: ConvertCatalog.Refusal? {
        let held = joinable
        return held.isEmpty ? ConvertCatalog.refusal(for: hovered)
            : ConvertCatalog.refusal(adding: newFiles(in: hovered, besides: held), to: held)
    }

    /// Changes what's showing, or what will be once files dragged over it are gone.
    private func show(_ new: Phase) {
        guard phase == .hovering else {
            phase = new
            return
        }
        beforeHover = new
        refusal = hoverRefusal
    }

    /// The drag left without dropping: back to what was showing.
    func endHover() {
        if isConverting { busyDrop = false }
        guard phase == .hovering else { return }
        refusal = nil
        phase = beforeHover ?? .idle
        hovered = []
        beforeHover = nil
    }

    /// Takes dropped files: added after the ones already held, or else on their own.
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
        let held = joinable
        let added = newFiles(in: urls, besides: held)
        // Dropped again, so it's this one that's meant, whatever was there before.
        let dropped = held.isEmpty ? [] : Set(urls.map(\.standardizedFileURL))
        let again = held.filter { dropped.contains($0.standardizedFileURL) }
        identify(added + again)
        beforeHover = nil
        refusal = nil
        hovered = []
        dropNotice = nil
        turnedAway = []
        tucked = false
        joinedLast = false
        unseen = false
        keepResult()
        showingLast = false
        output = nil
        unconverted = []
        if held.isEmpty {
            phase = .idle
            needRetry = []
            take(added)
        } else {
            phase = .choosing
            if files != held { hold(held) }
            recordBaseline(again)
            join(added)
        }
        checkHeld()
    }

    /// Holds dropped files with nothing held yet, or says why they can't be converted.
    private func take(_ added: [URL]) {
        guard accepts(added) else {
            files = added
            // Never held, so what they were doesn't matter.
            arrivals = [:]
            // Never the size of a folder, app or disk dropped by mistake: adding up
            // everything inside could take minutes.
            measureFiles(added.filter { !ConvertCatalog.isFolder($0) && !Self.isPackage($0) })
            targets = []
            show(.refused(ConvertCatalog.refusal(for: added)
                          ?? .init(title: "Can't convert these", detail: "Drop them again in a moment.")))
            log.info("refused \(added.count) file(s)")
            return
        }
        hold(added)
        recordBaseline(added)
        justDropped = true
        log.info("staged \(added.count) file(s)")
    }

    // MARK: Holding

    /// Adds files after those held. Ones that would leave nothing to convert them all
    /// to are turned away instead, and what was held stays as it was.
    private func join(_ added: [URL]) {
        guard !added.isEmpty else {
            dropNotice = "Already here."
            return
        }
        if let refusal = ConvertCatalog.refusal(adding: added, to: files) {
            dropNotice = "\(refusal.title). \(refusal.detail)"
            turnedAway = added
            log.info("turned away \(added.count) file(s)")
            return
        }
        hold(files + added)
        recordBaseline(added)
        joinedLast = true
        justDropped = true
        log.info("added \(added.count) file(s)")
    }

    /// The files in `urls` that aren't in `held` yet, each once.
    private func newFiles(in urls: [URL], besides held: [URL]) -> [URL] {
        var seen = Set(held.map(\.standardizedFileURL))
        return urls.filter { seen.insert($0.standardizedFileURL).inserted }
    }

    /// Every change to which files are held comes through here, so the formats, sizes
    /// and the rest always match them.
    private func hold(_ urls: [URL]) {
        guard !urls.isEmpty else {
            reset()
            return
        }
        measureFiles(urls)
        picker.close()
        files = urls
        let kept = Set(urls)
        baselines = baselines.filter { kept.contains($0.key) }
        accepted = accepted.filter { kept.contains($0.key) }
        doubted.formIntersection(kept)
        needRetry.formIntersection(kept.union(news.gone))
        targets = ConvertCatalog.targets(for: urls)
        traits = HeldTraits(files: urls, targets: targets)
        preferred = remembered(in: targets, for: urls)
        show(.choosing)
    }

    /// Takes one file out; the file itself is never touched.
    func remove(_ url: URL) {
        guard isHolding, phase != .hovering, files.contains(url) else { return }
        dropNotice = nil
        joinedLast = false
        news.forget([url])
        hold(files.filter { $0 != url })
        checkHeld()
    }

    /// Moves a held file to `index` in the merging order. The formats stay put: their
    /// buttons would otherwise shuffle as a photo passes a PDF.
    func move(_ url: URL, to index: Int) {
        guard isHolding, phase != .hovering, let from = files.firstIndex(of: url) else { return }
        let to = min(max(index, 0), files.count - 1)
        guard to != from else { return }
        files.insert(files.remove(at: from), at: to)
    }

    /// Not while something that happened to the files is waiting for an OK, as for converting.
    var canDragHeldOut: Bool { isHolding && phase != .hovering && !news.needsOK }

    /// A held file to drag out: looked at now, so it's still the one that was dropped. None if
    /// it isn't; then the panel says what happened to it.
    func heldToDrag(_ file: URL) async -> [URL] {
        guard canDragHeldOut, files.contains(file) else { return [] }
        let found = await inspect([file])
        // Something else can have been found, or the file taken out, meanwhile.
        guard canDragHeldOut, files.contains(file) else { return [] }
        doubted.formUnion(found.renumbered)
        guard found.found[file] != nil, found.replaced.isEmpty, found.renumbered.isEmpty, found.unverified.isEmpty else {
            checkHeld()
            return []
        }
        return [file]
    }

    /// Shows the usual cards with the files still held, or brings them back.
    func tuck(_ tuck: Bool) {
        tucked = tuck && isHolding
    }

    /// The camera or timer is opening: files still to be converted stay held, anything
    /// else on show goes.
    func makeWay() {
        showLast(false)
        if !isHolding, !isCovered { leave() }
    }

    /// Whether files were dropped since the last time this was asked and are still
    /// held: the closed notch says so for a moment.
    func takeJustDropped() -> Bool {
        defer { justDropped = false }
        return justDropped && isHolding
    }

    /// Whether files joined the ones held since this was last asked: the strip shows
    /// where they went.
    func takeJoined() -> Bool {
        defer { joinedLast = false }
        return joinedLast
    }

    /// Knows the files just dropped by what they were then from now on.
    private func recordBaseline(_ added: [URL]) {
        news.forget(added)
        for file in added {
            accepted[file] = nil
            doubted.remove(file)
            baselines[file] = arrivals.removeValue(forKey: file)
        }
        guard !added.isEmpty else { return }
        picker.verify()
        onFilesReplaced?()
    }

    /// Looks up which files these are, as they're dropped.
    private func identify(_ urls: [URL]) {
        let look = DropLook(urls, checker: checker)
        arrivals = Dictionary(urls.map { ($0, look) }) { $1 }
    }

    /// A file that couldn't be identified at drop time needs an OK when it turns up.
    /// Only the caller may publish this snapshot, after checking it's still current.
    private func inspect(_ inputs: [URL]) async -> HeldCheck {
        await Self.inspect(inputs, baselines: baselines, accepted: accepted, checker: checker)
    }

    @concurrent
    private static func inspect(_ inputs: [URL], baselines: [URL: DropLook], accepted: [URL: FileIdentity],
                                checker: Checker) async -> HeldCheck {
        var known = accepted
        for file in inputs where known[file] == nil {
            guard !Task.isCancelled else { return HeldCheck() }
            known[file] = await baselines[file]?.identity(of: file)
        }
        guard !Task.isCancelled else { return HeldCheck() }
        var result = await checker(inputs, known)
        result.unverified = result.found.filter { known[$0.key] == nil }
        result.renumbered = Set(result.found.filter { file, now in known[file].map { $0.inode != now.inode } ?? false }.keys)
            .subtracting(result.replaced)
        return result
    }

    /// Looks at whether the held files are still there, and still the same ones. Files
    /// moved, renamed or binned since they were dropped can't be converted.
    private func checkHeld() {
        guard isHolding else { return }
        check?.cancel()
        checkNumber += 1
        let number = checkNumber
        check = Task { [files] in
            let found = await inspect(files)
            guard number == checkNumber, isHolding else { return }
            settle(found)
        }
    }

    /// Brings what's held up to date with what was found. Never agrees to a change itself:
    /// what went or was replaced waits in `news`, with the old file still the one to
    /// compare with, until `acknowledge()`.
    private func settle(_ found: HeldCheck) {
        let gone = files.filter(found.gone.contains)
        news.gone += gone
        let held = Set(files)
        let replaced = found.replaced.union(found.renumbered.intersection(doubted))
        news.replaced = found.found.filter { replaced.contains($0.key) && held.contains($0.key) }
        news.unreachable = files.filter(found.unreachable.contains)
        news.unverified = found.unverified.filter { held.contains($0.key) }
        if !news.needsOK, news.unreachable.isEmpty { news.stoppedConverting = false }
        // The pages were another file's.
        if news.needsOK { picker.close() }
        let retry = turnedAway
        turnedAway = []
        guard !gone.isEmpty else { return }
        log.info("\(gone.count) held file(s) gone")
        let rest = files.filter { !found.gone.contains($0) }
        if !retry.isEmpty { dropNotice = nil }
        if !rest.isEmpty {
            hold(rest)
            if !retry.isEmpty { join(retry) }
        } else if !retry.isEmpty {
            take(retry)
        } else {
            showGone()
            return
        }
        if !retry.isEmpty { checkHeld() }
    }

    /// Nothing is left to hold: says what went, until the user closes it.
    private func showGone() {
        files = news.gone
        targets = []
        filesSize = 0
        let one = files.count == 1
        show(.refused(.init(title: one ? "\(files[0].lastPathComponent) has moved or gone" : "These files have moved or gone",
                            detail: "Drop \(one ? "it" : "them") again from where \(one ? "it is" : "they are") now.")))
    }

    /// The user has read what happened to the held files, and said OK. Only to what they
    /// were told: a file replaced once more since is news again.
    func acknowledge() {
        guard news.needsOK else { return }
        check?.cancel()
        checkNumber += 1
        accepted.merge(news.replaced) { $1 }
        accepted.merge(news.unverified) { $1 }
        doubted = []
        let onlyGone = !isHolding && files == news.gone
        news = HeldNews(unreachable: news.unreachable)
        if !onlyGone { needRetry.formIntersection(files) }
        if onlyGone { dismiss() }
    }

    // MARK: Converting

    /// One PDF is held, so some of its pages can be chosen.
    var canPickPages: Bool { files.count == 1 && ConvertCatalog.kind(of: files[0]) == .pdf }

    func pickPages() {
        guard isHolding, canPickPages, !news.needsOK else { return }
        picker.open(files[0])
    }

    /// Makes the PDF of the pages typed, if they're all there.
    func takePages() {
        guard canPickPages, let pages = picker.submit() else { return }
        convert(to: .somePages, pages: pages)
    }

    /// Not while something that happened to the files is waiting for the user's OK.
    func convert(to target: ConvertTarget, pages: PagePicker.Picked? = nil) {
        guard phase == .choosing || phase.isFailure, !files.isEmpty, !news.needsOK else { return }
        let files = self.files
        // Not a format to offer first next time.
        if target != .somePages, let kind = files.first.flatMap(ConvertCatalog.kind(of:)) {
            UserDefaults.standard.set(target.rawValue, forKey: Self.lastChoiceKey(kind))
        }
        let options = Converters.Options(stripLocation: settings.convertStripLocation,
                                         useWord: settings.convertUseWord,
                                         pages: pages?.selection, pagesFrom: pages?.revision)
        picker.close()
        let destination = settings.convertSaveLocation
        let folder = settings.convertFolder
        let combining = ConvertCatalog.combines(files, into: target)
        let total = combining ? 1 : files.count
        output = nil
        unconverted = []
        news = HeldNews()
        dropNotice = nil
        turnedAway = []
        check?.cancel()
        checkNumber += 1
        tucked = false
        showingLast = false
        phase = .converting(target: target, done: 0, total: total, fraction: 0)
        jobNumber += 1
        let number = jobNumber

        // Two smaller PDFs at once could take two gigabytes. (Office and the like take turns by
        // themselves, a file at a time: see `AppUse`.)
        let before = target == .smallerPDF ? left.values.filter { $0.target == target }.map(\.job) : []

        // The service lives as long as the app, so holding it here is fine.
        checkingInputs = true
        job = Task { [sizer, converter, placer] in
            for one in before { await one.value }
            let found = await inspect(files)
            guard number == jobNumber, !Task.isCancelled else { return }
            checkingInputs = false
            if !found.gone.isEmpty || !found.replaced.isEmpty || !found.unverified.isEmpty || !found.unreachable.isEmpty {
                self.holdBack(found)
                return
            }
            let progress = ProgressRelay { done, fraction in
                guard number == self.jobNumber, case .converting = self.phase else { return }
                self.phase = .converting(target: target, done: done, total: total, fraction: fraction)
            }
            let outcome = await Self.run(files, known: found.found, to: target, combining: combining, options: options,
                                         destination: destination, folder: folder, sizer: sizer,
                                         converter: converter, placer: placer, progress: progress.report)
            // Stopped, even if only as the results were placed or measured.
            guard number == jobNumber else {
                self.endLeft(number, saved: outcome.saved, files: files)
                return
            }
            self.finish(outcome, target: target)
        }
    }

    /// A conversion that was stopped has ended: what it had saved by then goes to the Bin.
    private func endLeft(_ number: Int, saved: [SavedOutput], files: [URL]) {
        left[number] = nil
        // Beside other files or another conversion, a Bin that refuses is only mentioned.
        bin(saved, aside: jobNumber != number + 1 || self.files != files)
    }

    /// Files went or were replaced while they were held, so the conversion waits for an OK
    /// and to be asked for again: what it would make isn't what was chosen.
    private func holdBack(_ found: HeldCheck) {
        job = nil
        busyDrop = false
        let total = files.count
        phase = .choosing
        settle(found)
        news.stoppedConverting = news.needsOK || !news.unreachable.isEmpty
        // None of them was converted.
        if isHolding { needRetry.formUnion(files) }
        onFinish?(0, total, true)
    }

    /// Back to the formats at once. What can't be interrupted ends out of sight (`left`).
    func stop() {
        guard case .converting(let target, _, _, _) = phase, let job else { return }
        job.cancel()
        // While the files are only being looked at there's nothing to wait for, and a drive
        // that's asleep could take long.
        if !checkingInputs {
            left[jobNumber] = (target, job)
            noteIfLate(jobNumber, target)
        }
        checkingInputs = false
        jobNumber += 1
        self.job = nil
        busyDrop = false
        phase = .choosing
    }

    /// macOS once never ended a video export that was stopped: until it does, an update waits to
    /// restart, as something may still be written.
    private func noteIfLate(_ number: Int, _ target: ConvertTarget) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard self?.left[number] != nil else { return }
            log.error("A conversion to \(target.rawValue, privacy: .public) hasn't ended 15 seconds after it was stopped")
        }
    }

    /// Moves what was just made to the Bin (originals are never touched) and offers
    /// the formats again.
    func undo() {
        let made = output?.records ?? []
        output = nil
        unconverted = []
        phase = .choosing
        bin(made)
    }

    /// Moves what a conversion made to the Bin, as far as it's still as this saved it:
    /// replaced or written to since, or put in its folder, it stays. If that fails, says so: in
    /// its place while its files are still on show, or else beside what's there now.
    private func bin(_ made: [SavedOutput], aside: Bool = false) {
        guard !made.isEmpty else { return }
        let number = jobNumber
        let files = files
        binning += 1
        Task { [recycle] in
            defer { binning -= 1 }
            let left = await Self.bin(made, with: recycle)
            guard !left.isEmpty else { return }
            guard !aside, number == jobNumber, phase == .choosing, self.files == files else { return mention(left) }
            phase = .failed(left.count > 1 ? "Couldn't move the new files to the Bin; they're where they were saved."
                            : "Couldn't move the new file to the Bin; it's where it was saved.")
        }
    }

    /// What's still there of an earlier conversion. With nothing on show, that's shown itself.
    private func mention(_ left: [URL]) {
        let one = left.count == 1
        let title = "Couldn't move \(one ? "“\(left[0].lastPathComponent)”" : "\(left.count) files") to the Bin"
        let detail = "\(one ? "It was" : "They were") made by an earlier conversion, and \(one ? "is" : "are") still where \(one ? "it was" : "they were") saved."
        leftover = "\(title). \(detail)"
        guard underlying == .idle else { return }
        files = left
        targets = []
        measureFiles(left)
        show(.refused(.init(title: title, detail: detail)))
        unseen = !panelIsOpen || isCovered
    }

    /// Looks at what was made right before it goes, and moves it from the same place: back on
    /// the main thread in between, something else could come first. Off it, as a folder of
    /// thousands takes a while to look through. What it couldn't move, and is still as it was made.
    @concurrent
    private static func bin(_ made: [SavedOutput], with recycle: Recycler) async -> [URL] {
        let urls = made.flatMap { $0.removable() }
        guard !urls.isEmpty else { return [] }
        do {
            try await recycle(urls)
            return []
        } catch {
            log.error("moving results to the Bin failed: \(error.localizedDescription, privacy: .private)")
            return made.flatMap { $0.removable() }
        }
    }

    func showInFinder(_ output: ConvertOutput) {
        Task {
            // One that has gone would show nothing at all.
            let there = await filesToShow(output)
            if !there.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(there) }
        }
    }

    /// What's still there of a result, looked at now. The panel says so if that's not all, and
    /// may have closed meanwhile.
    func filesToShow(_ output: ConvertOutput) async -> [URL] {
        var output = output
        output.changes = await look(output)
        // A later look may have been quicker, and found more.
        guard let now = result(output.id) else { return output.toShow }
        let still = Set(now.toShow)
        return output.toShow.filter(still.contains)
    }

    /// Lets go of what's on show. Files that couldn't be converted stay, to try again.
    func dismiss() {
        guard !isConverting else { return }
        reset(holding: underlying == .finished ? unconverted : [])
    }

    /// The same without having been asked to let go of it: a result stays in the tray for
    /// a while.
    private func leave() {
        guard !isConverting else { return }
        keepResult()
        dismiss()
    }

    // MARK: The last conversion

    /// Only where the files are and which they were. Never among the held files, so they
    /// can't end up in the next conversion.
    private func keepResult() {
        guard let output else { return }
        last = output
        expireLast()
    }

    /// Shows it in the open panel, or goes back to what was there.
    func showLast(_ show: Bool) {
        showingLast = show && last != nil && !isConverting
        if !show { expireLast() }
    }

    func dismissLast() {
        last = nil
        showingLast = false
        expiry?.cancel()
    }

    /// Lets go of it five minutes after it was first seen, or once it's no longer being
    /// looked at or dragged. Goes by the date, so time asleep counts.
    private func expireLast() {
        expiry?.cancel()
        guard let seen = last?.seen, !showingLast, !isDraggingOut else { return }
        let left = Self.lastKept - now().timeIntervalSince(seen)
        guard left > 0 else {
            dismissLast()
            return
        }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled else { return }
            self?.expireLast()
        }
    }

    /// The panel closed: what was on show goes, unless it's files still to be converted,
    /// or it's still working or just finished out of sight.
    func panelClosed() {
        panelIsOpen = false
        // A drag that passed by: back to what was there, which may be a result that
        // hasn't been seen yet.
        if phase == .hovering { endHover() }
        isReordering = false
        picker.panelClosed()
        showLast(false)
        guard !isConverting, !unseen else { return }
        if isHolding {
            // Seen: a failure's message, and why a drop wasn't added. Not necessarily what
            // happened to the files, which waits for an OK.
            phase = .choosing
            dropNotice = nil
            if !tucked, !isCovered { leftover = nil }
            joinedLast = false
            return
        }
        if !news.gone.isEmpty {
            showGone()
            return
        }
        leave()
    }

    func panelOpened() {
        panelIsOpen = true
        noteSeen()
        // The tray has it now.
        if last != nil, last?.seen == nil { last?.seen = now() }
        expireLast()
        checkHeld()
    }

    private func noteSeen() {
        // Opened by a drag passing over: the result it covers still hasn't been seen.
        guard phase != .hovering, !isCovered else { return }
        unseen = false
        if phase == .finished, output?.seen == nil { output?.seen = now() }
    }

    /// Back to nothing, or to holding only `rest`.
    private func reset(holding rest: [URL] = []) {
        let known = (accepted, baselines)
        defer {
            if !rest.isEmpty {
                (accepted, baselines) = known
                hold(rest)
            }
        }
        phase = .idle
        picker.close()
        files = []
        hovered = []
        tucked = false
        news = HeldNews()
        said = nil
        dropNotice = nil
        leftover = nil
        needRetry.formIntersection(rest)
        turnedAway = []
        unconverted = []
        accepted = [:]
        doubted = []
        baselines = [:]
        arrivals = [:]
        traits = HeldTraits()
        check?.cancel()
        checkNumber += 1
        joinedLast = false
        stripOffset = 0
        isReordering = false
        justDropped = false
        targets = []
        output = nil
        refusal = nil
        preferred = nil
        busyDrop = false
        filesSize = nil
        dropNumber += 1
        sizing?.cancel()
        beforeHover = nil
    }

    private func finish(_ outcome: Outcome, target: ConvertTarget) {
        job = nil
        busyDrop = false
        if outcome.cancelled {
            phase = .choosing
            bin(outcome.saved)
            return
        }
        // Seen already if the panel is open; otherwise it waits for the next opening. A
        // failure too, or the panel closing again (as the Mac sleeps) would clear the reason
        // and the formats to try again.
        unseen = !panelIsOpen || isCovered
        // If nothing was made it's all of them, whichever is to blame.
        needRetry = outcome.failures.isEmpty ? [] : Set(outcome.made.isEmpty ? files : outcome.failedInputs)
        if outcome.made.isEmpty {
            phase = .failed(Self.failureText(outcome.failures))
            onFinish?(0, max(outcome.failures.count, 1), true)
            return
        }
        var made = ConvertOutput(outcome, target: target)
        if !unseen { made.seen = now() }
        output = made
        dismissLast()
        unconverted = outcome.failedInputs
        phase = .finished
        onFinish?(outcome.converted, outcome.converted + outcome.failures.count, made.report.needsLook)
    }

    /// Every reason, each once.
    private static func failureText(_ failures: [ConvertError]) -> String {
        var said: [String] = []
        for line in failures.map(\.description) where !said.contains(line) { said.append(line) }
        return said.isEmpty ? "Couldn't convert these." : said.joined(separator: " ")
    }

    /// Looks at whether what was made is still there, and still what was made.
    func look(at output: ConvertOutput) {
        Task { _ = await filesToDrag(output.id) }
    }

    private func result(_ id: ConvertOutput.ID) -> ConvertOutput? { [output, last].compactMap(\.self).first { $0.id == id } }

    /// The files to drag out of a result: every one of them, in order. None if something
    /// has happened to them since that hasn't been said yet: then the panel says so, and
    /// the next drag takes the rest.
    func filesToDrag(_ id: ConvertOutput.ID) async -> [URL] {
        guard let asked = result(id) else { return [] }
        let before = asked.changes
        let changes = await look(asked)
        // Something else can have been found, and said, meanwhile.
        guard let now = result(id), changes == before, changes == now.changes else { return [] }
        return now.available
    }

    /// Notes what has happened to a result, if it's still here and no later look has.
    private func look(_ asked: ConvertOutput) async -> ConvertOutput.Changes {
        looks += 1
        let number = looks
        let changes = await looker(asked)
        guard number > lastLook else { return changes }
        lastLook = number
        if output?.id == asked.id, output?.changes != changes { output?.changes = changes }
        if last?.id == asked.id, last?.changes != changes { last?.changes = changes }
        return changes
    }

    /// Puts the text of a result on the clipboard. nil when there's nothing to say about it:
    /// the result is no longer showing, something else was copied meanwhile, or the file
    /// isn't the one that was made, which the panel then says. False if it can't be read.
    func copyText(_ id: ConvertOutput.ID, to pasteboard: NSPasteboard = .general,
                  read: @escaping @Sendable (URL) async -> String? = ConvertService.text(of:)) async -> Bool? {
        let copies = pasteboard.changeCount
        guard output?.id == id, let file = await filesToDrag(id).first else { return nil }
        let text = await read(file)
        // Looked at again, as it's only then known which file that was.
        guard await filesToDrag(id).first == file, output?.id == id, pasteboard.changeCount == copies else { return nil }
        guard let text else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Off the main thread: the disk it was saved to may be slow.
    @concurrent
    static func text(of file: URL) async -> String? { try? String(contentsOf: file, encoding: .utf8) }

    /// Back to the files that couldn't be converted, to choose a format for them again.
    func retryUnconverted() {
        guard phase == .finished, !unconverted.isEmpty else { return }
        leave()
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
        // The last one's is no use now, and a big folder could take it a while yet.
        sizing?.cancel()
        sizing = Task {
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
        case .original: files.count > 1 ? "next to the originals" : "next to the original"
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
