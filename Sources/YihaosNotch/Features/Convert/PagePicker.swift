import Foundation
import Observation

/// The box for choosing pages of the held PDF. What's typed goes with the file.
@MainActor
@Observable
final class PagePicker {
    /// How many pages a PDF has; throws when they can't all be had. Tests pass a fake.
    typealias Counter = @Sendable (URL) async throws -> Int

    private(set) var isOpen = false
    var draft = "" {
        didSet { if draft != oldValue { insists = false } }
    }
    /// How many pages the file has, once that's known.
    private(set) var count: Int?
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
    /// The count under way, if any (tests wait for it).
    @ObservationIgnored private(set) var counting: Task<Void, Never>?
    /// Counts openings, so a slow file's pages can't be taken for the next one's.
    @ObservationIgnored private var number = 0

    init(counter: @escaping Counter = { try await Converters.pageCount(of: $0) }) {
        self.counter = counter
    }

    func open(_ file: URL) {
        close()
        isOpen = true
        wantsKeyboard = true
        let number = number
        counting = Task { [counter] in
            let found: Result<Int, Error>
            do { found = .success(try await counter(file)) } catch { found = .failure(error) }
            guard number == self.number else { return }
            switch found {
            case .success(let count): self.count = count
            case .failure(let error):
                failure = (error as? ConvertError)?.description ?? ConvertError.unreadable(file.lastPathComponent).description
            }
        }
    }

    func close() {
        number += 1
        counting?.cancel()
        counting = nil
        if isOpen || isTyping || wantsKeyboard { letGoOfKeyboard() }
        isOpen = false
        draft = ""
        count = nil
        failure = nil
        insists = false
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
    private var typed: Result<PageSelection, PageSelection.Problem>? {
        guard let count else { return nil }
        do { return .success(try PageSelection(draft, last: count)) } catch { return .failure(error) }
    }

    var selection: PageSelection? { try? typed?.get() }

    /// Return: the pages to take, unless something's wrong with them, which is then said.
    func submit() -> PageSelection? {
        insists = selection == nil
        return selection
    }

    /// The line under the box. `needsLook` when it says what's wrong.
    var message: (text: String, needsLook: Bool) {
        if let failure { return (failure, true) }
        guard let count, let typed else { return ("Counting the pages…", false) }
        let all = count == 1 ? "It has 1 page" : "It has \(count) pages"
        switch typed {
        case .success(let selection):
            let taken = selection.pages.count
            return ("A new PDF with \(taken == 1 ? "1 page" : "\(taken) pages") of \(count), in this order.", false)
        case .failure(.empty): return ("\(all). Type the ones you want, in the order you want them.", insists)
        case .failure(.unfinished): return ("Up to which page? \(all).", insists)
        case .failure(.notAPage(let text)): return ("“\(text)” isn't a page. Type them like 1, 4-6.", true)
        case .failure(.outOfRange(let text, _)): return ("There's no page \(text). \(all).", true)
        case .failure(.twice(let page)): return ("Page \(page) is in there twice.", true)
        }
    }
}
