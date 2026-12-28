import AppKit
import Observation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Ask")

/// Summarising the held document or answering questions about it, on this Mac. Nothing is
/// saved: the answers and the file's words go when the file does.
@MainActor
@Observable
final class AskService {
    enum Phase: Equatable {
        /// The formats are showing.
        case closed
        /// Waiting for a question.
        case asking
        case working(Work)
        case summary([String])
        case answer(Asker.Answer)
        case failed(String)
    }

    enum Work: Equatable {
        case thinking
        /// Getting the words out of the file: a scan's pages take a while.
        case reading(Double)
        case part(Int, of: Int)
    }

    private(set) var phase: Phase = .closed
    /// The question being answered, or nil for a summary.
    private(set) var question: String?
    /// What's typed in the box. Kept when the panel closes, for as long as it's about the
    /// same file.
    var draft = "" {
        // Typed while the one before is still out of sight: a new question, about the file
        // that's being looked at.
        didSet {
            guard isCheckingDraft, draft != oldValue else { return }
            draftNumber += 1
            isCheckingDraft = false
            known = looking
        }
    }
    /// Whether it still is hasn't been seen yet, so it isn't shown or sent.
    private(set) var isCheckingDraft = false
    /// What the box shows of it.
    var typed: String {
        get { isCheckingDraft ? "" : draft }
        // The box says it's empty as it appears, too.
        set { if !isCheckingDraft || !newValue.isEmpty { draft = newValue } }
    }
    /// Why a question that was typed isn't there any more.
    private(set) var draftNote: String?
    static let draftWentNote = "This may not be the file your question was about, so the question was taken out."
    /// Ask… was clicked, so the box wants the keyboard. Clicking the box takes it too.
    private(set) var wantsKeyboard = false
    /// The box has the keyboard: the panel stays open wherever the pointer is.
    var isTyping = false
    /// Something finished while the pointer was elsewhere, so the panel stays open until
    /// the pointer has been back.
    private(set) var unseen = false
    /// This Mac has a model that can answer.
    private(set) var isAvailable = false

    /// Closes the box and gives the keyboard back to the app that had it.
    @ObservationIgnored var releaseKeyboard: (() -> Void)?
    /// Opens a page in a window of its own, from what the file had in it when it was checked.
    @ObservationIgnored var onShowPage: ((ClosestLine, Data) -> Void)?
    /// This file isn't what it was, so a page of it that's open isn't either.
    @ObservationIgnored var onFileReplaced: ((URL) -> Void)?
    /// A look at the file before its page opens (tests wait for it).
    @ObservationIgnored private(set) var pageCheck: Task<Void, Never>?
    @ObservationIgnored private let findModel: @MainActor () -> (any AskModel)?
    @ObservationIgnored private let read: Reader
    @ObservationIgnored private let isCurrent: Verifier
    @ObservationIgnored private let checkSigns: SignChecker
    @ObservationIgnored private let identify: Identifier
    @ObservationIgnored private var file: URL?
    /// Which file it was when it was last known to be the one the user means: as it was
    /// dropped, or as the panel opened. A question or a summary is only ever about that one.
    @ObservationIgnored private var known: Task<FileIdentity?, Never>?
    /// Which one is there now, being looked at for the draft.
    @ObservationIgnored private var looking: Task<FileIdentity?, Never>?
    /// The look at whether it's still that one (tests wait for it).
    @ObservationIgnored private(set) var draftCheck: Task<Void, Never>?
    @ObservationIgnored private var draftNumber = 0
    /// The file's words, kept between questions.
    @ObservationIgnored private var words: (revision: FileRevision, text: FileText)?
    /// A look at whether what's showing is still about the file (tests wait for it).
    @ObservationIgnored private(set) var check: Task<Void, Never>?
    /// That look isn't over, so nothing that was said is shown or can be copied.
    private(set) var isVerifying = false
    /// The question to show above the answer, hidden along with it.
    var shownQuestion: String? { isVerifying ? nil : question }
    @ObservationIgnored private var checkNumber = 0
    /// What's being worked on, if anything (tests wait for it).
    @ObservationIgnored private(set) var job: Task<Void, Never>?
    /// Counts jobs, so one that was stopped can't change what's showing now.
    @ObservationIgnored private var jobNumber = 0

    typealias Reader = @Sendable (URL, @escaping Converters.Progress) async throws -> FileText

    /// Whether a file is still what it was when it was read; tests pass a slow one.
    typealias Verifier = @Sendable (FileRevision, URL) async -> Bool

    /// The amounts in a summary or answer whose sign should be looked at; tests pass a slow one.
    typealias SignChecker = @Sendable ([String], FileText) async -> [String]

    /// Which file is there now; tests pass a slow one.
    typealias Identifier = @Sendable (URL) async -> FileIdentity?

    @concurrent
    private static func identity(of file: URL) async -> FileIdentity? {
        if case .found(let identity) = FileIdentity.lookup(file) { identity } else { nil }
    }

    @concurrent
    private static func checkSigns(in said: [String], against text: FileText) async -> [String] {
        SignCheck.amounts(in: said, against: text)
    }

    init(findModel: @escaping @MainActor () -> (any AskModel)? = AskService.appleModel,
         read: @escaping Reader = { try await AskReading.text(of: $0, progress: $1) },
         isCurrent: @escaping Verifier = { await $0.isCurrent($1) },
         identify: @escaping Identifier = { await AskService.identity(of: $0) },
         checkSigns: @escaping SignChecker = { await AskService.checkSigns(in: $0, against: $1) }) {
        self.checkSigns = checkSigns
        self.isCurrent = isCurrent
        self.identify = identify
        self.findModel = findModel
        self.read = read
    }

    static func appleModel() -> (any AskModel)? {
        if #available(macOS 26, *) { return AppleModel.current }
        return nil
    }

    var isWorking: Bool {
        if case .working = phase { true } else { false }
    }

    /// The panel stays open wherever the pointer is.
    var holdsPanel: Bool { isTyping || isWorking || unseen }

    /// Summarise and Ask are offered for the held file.
    var isOffered: Bool { isAvailable && file != nil }

    // MARK: Following the held files

    /// Which files are held changed: a question is always about the one file there.
    func filesChanged(_ files: [URL]) {
        let new = AskReading.canRead(files) ? files.first : nil
        guard new != file else { return }
        close()
        words = nil
        file = new
        rememberFile()
        refresh()
    }

    /// Another file was put in the held one's place, or it was dropped again: nothing
    /// that was read or said before counts any more.
    func fileReplaced() {
        guard let file else { return }
        let hadQuestion = !draft.isEmpty || draftNote != nil
        close()
        if hadQuestion { draftNote = Self.draftWentNote }
        words = nil
        rememberFile()
        onFileReplaced?(file)
    }

    private func rememberFile() { known = lookUp() }

    private func lookUp() -> Task<FileIdentity?, Never>? {
        file.map { file in Task { [identify] in await identify(file) } }
    }

    /// Whether a question that was never sent is still about the file it was typed for.
    private func checkDraft() {
        guard !draft.isEmpty, let known, let looking = lookUp() else { return }
        self.looking = looking
        draftNumber += 1
        let number = draftNumber
        isCheckingDraft = true
        draftCheck = Task {
            let was = await known.value, now = await looking.value
            // Something newer was typed, or it was looked at again since.
            guard number == self.draftNumber else { return }
            self.isCheckingDraft = false
            guard let was, let now, !was.isReplaced(by: now) else {
                self.draft = ""
                self.draftNote = Self.draftWentNote
                self.known = looking
                return
            }
        }
    }

    private func dropDraft() {
        draftNumber += 1
        isCheckingDraft = false
        draft = ""
        draftNote = nil
    }

    /// Back in sight with the panel open all along: the file may be another by now.
    func appeared() {
        if !isWorking { verify() }
        if !isCheckingDraft { checkDraft() }
    }

    func panelOpened() {
        refresh()
        verify()
        if draft.isEmpty { rememberFile() } else { checkDraft() }
    }

    /// Looks whether the file has been edited or replaced since it was read. On a slow disk
    /// that can take a moment.
    private func verify() {
        guard phase != .closed, let file, let words else { return }
        checkNumber += 1
        let number = checkNumber
        isVerifying = true
        check = Task { [isCurrent] in
            let current = await isCurrent(words.revision, file)
            // Something else has taken its place on show.
            guard number == self.checkNumber else { return }
            self.isVerifying = false
            if !current { self.fileReplaced() }
        }
    }

    /// Apple Intelligence may have been turned on or off, or finished downloading. Only
    /// looked at while there's a file to ask about.
    func refresh() {
        guard file != nil else { return }
        let available = findModel() != nil
        if available != isAvailable { isAvailable = available }
    }

    func panelClosed() {
        letGoOfKeyboard()
        unseen = false
        // What's being worked on goes on, and an answer is still there next time. So is a
        // question that wasn't sent, for the next Ask….
        if phase == .asking {
            phase = .closed
            draftNote = nil
        }
    }

    /// The box is out of sight.
    func panelHidden() {
        if isTyping || wantsKeyboard { letGoOfKeyboard() }
    }

    /// The pointer is on the panel.
    func seen() {
        if unseen { unseen = false }
    }

    // MARK: Asking

    /// Ask…: a box with the keyboard, and what was typed in it when the panel closed.
    func open() {
        guard isOffered, !isWorking else { return }
        checkDraft()
        question = nil
        phase = .asking
        wantsKeyboard = true
    }

    /// Back to the formats.
    func close() {
        stopJob()
        letGoOfKeyboard()
        unseen = false
        dropDraft()
        question = nil
        phase = .closed
    }

    /// Esc: gives the keyboard back, and leaves an answer where it is.
    func escape() {
        if phase == .asking { close() } else { letGoOfKeyboard() }
    }

    private func letGoOfKeyboard() {
        wantsKeyboard = false
        isTyping = false
        releaseKeyboard?()
    }

    func stop() {
        guard isWorking else { return }
        close()
    }

    func submit() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isWorking, !isCheckingDraft else { return }
        draft = ""
        run(question) { asker, text, _ in .answer(try await asker.answer(question, from: text)) }
    }

    func summarise() {
        run(nil) { asker, text, progress in
            .summary(Asker.points(in: try await asker.summary(of: text, progress: progress)))
        }
    }

    private typealias Step = @Sendable (Asker, FileText, @escaping @Sendable (Asker.Progress) -> Void) async throws -> Phase

    private func run(_ question: String?, _ step: @escaping Step) {
        guard let file, !isWorking else { return }
        guard let model = findModel() else {
            isAvailable = false
            phase = .failed(Self.message(for: AskError.unavailable))
            return
        }
        stopJob()
        self.question = question
        draftNote = nil
        phase = .working(.thinking)
        let meant = known
        let number = jobNumber
        job = Task { [read, checkSigns, identify] in
            let result: Phase
            var note: String?
            do {
                let was = await meant?.value
                // Before what can be a long read, if it's plain already.
                if let was, let now = await identify(file), was.isReplaced(by: now) { throw AskError.replaced }
                let (revision, text) = try await self.words(of: file, number: number, read: read)
                // The file the words came from is the one that was meant.
                guard let was, !was.isReplaced(by: revision.marks.identity) else { throw AskError.replaced }
                self.show(.working(.thinking), number)
                let done = try await step(Asker(model: model), text) { progress in
                    Task { @MainActor in self.show(progress, number) }
                }
                note = SignCheck.note(for: await checkSigns(Self.said(in: done), text))
                // Last, as it may have been changed or replaced at any time until now.
                guard await self.isCurrent(revision, file) else { throw AskError.changed }
                result = done
            } catch is CancellationError {
                return
            } catch {
                log.error("asking failed: \(String(describing: type(of: error)), privacy: .public)")
                if number == self.jobNumber {
                    if [.changed, .replaced].contains(error as? AskError) { self.words = nil }
                    if error as? AskError == .replaced {
                        self.question = nil
                        // From here on it's about the new one, unless something was typed before
                        // this was said.
                        if self.draft.isEmpty { self.rememberFile() }
                    }
                }
                note = nil
                result = .failed(Self.message(for: error))
            }
            guard number == self.jobNumber else { return }
            self.jobNumber += 1
            self.job = nil
            self.signNote = note
            self.phase = result
            self.unseen = true
        }
    }

    private static func said(in result: Phase) -> [String] {
        switch result {
        case .summary(let points): points
        case .answer(let answer): [answer.text ?? ""]
        default: []
        }
    }

    /// Off the main thread, except where macOS's text system needs it.
    private func words(of file: URL, number: Int, read: Reader) async throws -> (revision: FileRevision, text: FileText) {
        if let words, await isCurrent(words.revision, file) { return words }
        try Task.checkCancellation()
        words = nil
        // A scan's first page takes a second or two, and half a minute the first time ever.
        let slow = Task {
            try await Task.sleep(for: .seconds(1))
            if case .working(.thinking) = self.phase { self.show(.working(.reading(0)), number) }
        }
        defer { slow.cancel() }
        try await AskReading.checkSize(of: file)
        let progress: Converters.Progress = { fraction in
            Task { @MainActor in self.show(.working(.reading(fraction)), number) }
        }
        let revision: FileRevision, text: FileText
        if ConvertCatalog.kind(of: file) == .pdf {
            // From a copy, as its page can be shown later: it has to be the page that was read.
            (revision, text) = try await Self.readCopy(of: file, read: read, progress: progress)
        } else {
            guard let found = await FileRevision.of(file) else { throw AskError.changed }
            (revision, text) = (found, try await read(file, progress))
        }
        try Task.checkCancellation()
        guard await isCurrent(revision, file) else { throw AskError.changed }
        if number == jobNumber { words = (revision, text) }
        return (revision, text)
    }

    @concurrent
    private static func readCopy(of file: URL, read: Reader, progress: @escaping Converters.Progress) async throws -> (FileRevision, FileText) {
        let folder = try WorkFolder.ask.make()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try await FileSnapshot.take(file, in: folder)
        return (copy.revision, try await read(copy.url, progress))
    }

    private func show(_ new: Phase, _ number: Int) {
        guard number == jobNumber else { return }
        // News of the last pages can come in after the text did.
        if case .working(.reading(let fraction)) = new, words != nil || fraction >= 1 { return }
        phase = new
    }

    private func show(_ progress: Asker.Progress, _ number: Int) {
        guard number == jobNumber else { return }
        switch progress {
        case .part(let part, let total): phase = .working(.part(part, of: total))
        case .summary(let text):
            let points = Asker.points(in: text, isDone: false)
            if !points.isEmpty { growing = points }
        }
    }

    /// That an amount may have lost its minus, under the summary or answer that's showing.
    private(set) var signNote: String?

    /// The summary as it's written, before it's done.
    private(set) var growing: [String] = []

    private func stopJob() {
        checkNumber += 1
        isVerifying = false
        jobNumber += 1
        job?.cancel()
        job = nil
        growing = []
        signNote = nil
    }

    static func message(for error: Error) -> String {
        switch error {
        case AskError.language: "Apple's AI doesn't know this language yet."
        case AskError.declined: "Apple's AI won't answer this one."
        case AskError.unavailable: "Apple Intelligence isn't ready on this Mac. Check it's on in System Settings."
        case AskError.changed: "The file changed while it was being read. Try again."
        case AskError.replaced: "This may not be the file you asked about, so nothing was answered. Try again to use what's there now."
        case AskError.noText: "There are no words in this file."
        case AskError.tooLong: "That's too long for Apple's AI. Try a shorter question."
        case AskError.endless: "This is too long to summarise. Ask a question about it instead."
        case let error as ConvertError: message(for: error)
        default: "That didn't work. Try again."
        }
    }

    /// The same as when converting, but about reading.
    private static func message(for error: ConvertError) -> String {
        switch error {
        case .failed(let name): "Couldn't read \(name)."
        case .tooLarge(let name): "\(name) is too large to read here."
        case .noSpace(let name): "There isn't enough free space on this Mac to read \(name)."
        case .otherApp(let name):
            "macOS asked whether this app may open \(name) from another app. If you allowed it, try again."
        default: error.description.replacing(", so nothing was made", with: "")
        }
    }

    /// The file's words, or some of them, were read from pictures of its pages.
    var isFromScan: Bool { words?.text.isFromScan ?? false }

    // MARK: Checking the closest line

    /// The closest line on show, as it can be looked up in the file.
    var closestLine: ClosestLine? {
        guard !isVerifying, let file, case .answer(let answer) = phase, let line = answer.line else { return nil }
        return ClosestLine(file: file, text: line.text,
                           // The only page has no number.
                           page: ConvertCatalog.kind(of: file) == .pdf ? line.page ?? 1 : nil,
                           isNumbered: line.page != nil, isFromScan: line.isFromScan, signNote: signNote)
    }

    /// Opens the page that line is on, if the file is still the one that was read.
    func showPage() {
        guard let line = closestLine, line.page != nil, let revision = words?.revision else { return }
        let number = jobNumber
        pageCheck?.cancel()
        pageCheck = Task { [isCurrent] in
            let contents = await Self.contents(of: line.file)
            let current = await isCurrent(revision, line.file)
            guard number == self.jobNumber, !Task.isCancelled, self.file == line.file else { return }
            guard current else { return self.fileReplaced() }
            guard let contents else { return NSSound.beep() }
            // Those very bytes, whatever the file has been since.
            guard contents.revision.digest == revision.digest else { return self.fileReplaced() }
            self.onShowPage?(line, contents.data)
        }
    }

    /// All of it as it is now, and which version that is: PDFKit reads a file as it goes along,
    /// by when it can be another. It's read from a copy as it's needed, so a long scan isn't
    /// held in memory. The copy has no name any more by the time this returns, and is gone once
    /// the data is.
    @concurrent
    static func contents(of file: URL) async -> (data: Data, revision: FileRevision)? {
        guard let folder = try? WorkFolder.ask.make() else { return nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        guard let copy = try? await FileSnapshot.take(file, in: folder),
              let data = try? Data(contentsOf: copy.url, options: .alwaysMapped) else { return nil }
        return (data, copy.revision)
    }

    /// The text of what's showing, for Copy.
    var copyable: String? {
        guard !isVerifying else { return nil }
        return switch phase {
        case .summary(let points): points.map { "• \($0)" }.joined(separator: "\n")
        case .answer(let answer): answer.text
        default: nil
        }
    }
}
