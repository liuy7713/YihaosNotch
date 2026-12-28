import Foundation
import Observation

/// The box for choosing pages of the held PDF. What's typed is kept when the panel closes, for
/// as long as the file is exactly what it was: in another version, page 4 can be another page.
@MainActor
@Observable
final class PagePicker {
    /// How many pages a PDF has; throws when they can't all be had. Tests pass a fake.
    typealias Counter = @Sendable (URL) async throws -> Int
    /// Whether a file is still what it was when its pages were counted; tests pass a slow one.
    typealias Verifier = @Sendable (FileRevision, URL) async -> Bool

    /// Pages, and the file they were chosen in.
    struct Picked: Sendable {
        let selection: PageSelection
        let revision: FileRevision
    }

    private(set) var isOpen = false
    var draft = "" {
        didSet { if draft != oldValue { insists = false } }
    }
    /// How many pages the file has, once that's known.
    var count: Int? { counted?.count }
    private var counted: (count: Int, revision: FileRevision)?
    /// Whether the file is still that one hasn't been seen yet, so what was typed isn't shown
    /// or used.
    private(set) var isChecking = false
    /// Typed during that look, so it stays whatever the look finds.
    private var isNew = false
    /// What the box shows of what was typed.
    var typed: String {
        get { isChecking && !isNew ? "" : draft }
        set {
            // The box says it's empty as it appears, too.
            if isChecking, !isNew {
                guard !newValue.isEmpty else { return }
                isNew = true
            }
            draft = newValue
        }
    }
    /// It wasn't, so what was typed went and the pages were counted again.
    private(set) var hasChanged = false
    /// Why its pages can't be chosen.
    private(set) var failure: String?
    /// Return was pressed on something that isn't finished.
    private(set) var insists = false
    /// The box was just opened, so it wants the keyboard.
    private(set) var wantsKeyboard = false
    /// The box has the keyboard: the panel stays open wherever the pointer is.
    var isTyping = false
    /// Gives the keyboard back to the app that had it.
    @ObservationIgnored var releaseKeyboard: (() -> Void)?
    @ObservationIgnored private let counter: Counter
    @ObservationIgnored private let isCurrent: Verifier
    @ObservationIgnored private var file: URL?
    /// The count under way, if any (tests wait for it).
    @ObservationIgnored private(set) var counting: Task<Void, Never>?
    /// A look at whether the file is still the one that was counted (tests wait for it).
    @ObservationIgnored private(set) var check: Task<Void, Never>?
    /// Counts counts and looks, so a slow file's pages can't be taken for the next one's.
    @ObservationIgnored private var number = 0

    init(counter: @escaping Counter = { try await Converters.pageCount(of: $0) },
         isCurrent: @escaping Verifier = { await $0.isCurrent($1) }) {
        self.counter = counter
        self.isCurrent = isCurrent
    }

    func open(_ file: URL) {
        if self.file != file || failure != nil {
            forget()
            self.file = file
            count(file)
        } else {
            verify()
        }
        isOpen = true
        wantsKeyboard = true
    }

    private func count(_ file: URL) {
        number += 1
        let number = number
        counting = Task { [counter, isCurrent] in
            let found: Result<(Int, FileRevision), Error>
            do {
                let (count, revision) = try await Converters.countPages(of: file, with: counter)
                guard await isCurrent(revision, file) else { throw ConvertError.changed(file.lastPathComponent) }
                found = .success((count, revision))
            } catch {
                found = .failure(error)
            }
            guard number == self.number else { return }
            switch found {
            case .success(let counted): self.counted = counted
            case .failure(let error):
                failure = (error as? ConvertError)?.description ?? ConvertError.unreadable(file.lastPathComponent).description
            }
        }
    }

    /// Looks whether the file has been edited or replaced since its pages were counted. (A
    /// count that isn't over looks itself.)
    func verify() {
        guard let file, let counted else { return }
        number += 1
        let number = number
        isChecking = true
        isNew = false
        check = Task { [isCurrent] in
            let current = await isCurrent(counted.revision, file)
            guard number == self.number else { return }
            self.isChecking = false
            guard !current else { return }
            let new = self.isNew ? self.draft : "", wentOld = !self.isNew && !self.draft.isEmpty
            self.forget()
            self.draft = new
            self.hasChanged = wentOld
            self.file = file
            self.count(file)
        }
    }

    /// Back in sight with the panel open all along: the file may have been edited by now.
    func appeared() {
        if !isChecking { verify() }
    }

    private func forget() {
        number += 1
        counting?.cancel()
        counting = nil
        check?.cancel()
        isChecking = false
        hasChanged = false
        file = nil
        draft = ""
        counted = nil
        failure = nil
        insists = false
    }

    /// Back, or the file has gone: what was typed goes too.
    func close() {
        forget()
        leave()
    }

    /// What was typed is there again the next time this file's pages are picked.
    func panelClosed() {
        insists = false
        leave()
    }

    private func leave() {
        if isOpen || isTyping || wantsKeyboard { letGoOfKeyboard() }
        isOpen = false
    }

    /// The box is out of sight, behind the usual cards or a file dragged over.
    func hidden() {
        if isTyping || wantsKeyboard { letGoOfKeyboard() }
    }

    private func letGoOfKeyboard() {
        wantsKeyboard = false
        isTyping = false
        releaseKeyboard?()
    }

    /// The pages typed so far, or what's wrong with them. nil until the file's are counted.
    private var parsed: Result<PageSelection, PageSelection.Problem>? {
        guard !isChecking, let count else { return nil }
        do { return .success(try PageSelection(draft, last: count)) } catch { return .failure(error) }
    }

    var selection: PageSelection? { try? parsed?.get() }

    /// Return: the pages to take, unless something's wrong with them, which is then said.
    func submit() -> Picked? {
        insists = selection == nil
        guard let selection, let counted else { return nil }
        return Picked(selection: selection, revision: counted.revision)
    }

    /// The line under the box. `needsLook` when it says what's wrong.
    var message: (text: String, needsLook: Bool) {
        if let failure { return (failure, true) }
        guard let count, let parsed else { return ("Counting the pages…", false) }
        let all = (hasChanged ? "The file has changed since. " : "") + (count == 1 ? "It has 1 page" : "It has \(count) pages")
        switch parsed {
        case .success(let selection):
            let taken = selection.pages.count
            return ("A new PDF with \(taken == 1 ? "1 page" : "\(taken) pages") of \(count), in this order.", false)
        case .failure(.empty): return ("\(all). Type the ones you want, in the order you want them.", insists)
        case .failure(.unfinished): return ("Up to which page? \(all).", insists)
        case .failure(.notAPage(let text)): return ("“\(Self.short(text))” isn't a page. Type them like 1, 4-6.", true)
        case .failure(.outOfRange(let text, _)): return ("There's no page \(Self.short(text)). \(all).", true)
        case .failure(.twice(let page)): return ("Page \(page) is in there twice.", true)
        case .failure(.tooLong): return ("That's too long to be pages. Type them like 1, 4-6.", true)
        }
    }

    private static func short(_ text: String) -> String { text.count > 24 ? text.prefix(24) + "…" : text }
}
