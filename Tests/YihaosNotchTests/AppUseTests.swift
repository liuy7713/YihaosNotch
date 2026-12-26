import Foundation
import Synchronization
import Testing
@testable import YihaosNotch

/// Waits for whoever opens it.
private actor Latch {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        for one in waiting { one.resume() }
        waiting = []
    }
}

/// What happened, in order.
private final class Noted<One: Sendable>: Sendable {
    private let list = Mutex<[One]>([])
    var all: [One] { list.withLock { $0 } }
    func add(_ one: One) { list.withLock { $0.append(one) } }
    func clear() { list.withLock { $0 = [] } }
}

struct AppUseTests {
    @Test func turnsComeInOrderAndPerApp() async throws {
        let use = AppUse(), order = Noted<Int>()
        #expect(!use.isBusy)
        let first = try await use.turn(for: .word)
        // Another app isn't waited for.
        try await use.turn(for: .excel).end()
        var others: [Task<Void, any Error>] = []
        for number in 1...3 {
            let isQueued = Latch()
            others.append(Task {
                await isQueued.open()
                let turn = try await use.turn(for: .word)
                order.add(number)
                turn.end()
            })
            await isQueued.pass()
            try await Task.sleep(for: .milliseconds(30))
        }
        // One that gives up isn't in anyone's way.
        others[1].cancel()
        await #expect(throws: CancellationError.self) { try await others[1].value }
        #expect(order.all.isEmpty && use.isBusy)
        first.end()
        for index in [0, 2] { try await others[index].value }
        #expect(order.all == [1, 3] && !use.isBusy)
    }

    @Test func cleaningUpKeepsTheTurn() async throws {
        let use = AppUse(), latch = Latch()
        let turn = try await use.turn(for: .pages)
        turn.cleanUp { await latch.pass() }
        turn.end()
        #expect(use.isBusy)
        let next = Task { try await use.turn(for: .pages) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(use.isBusy)
        await latch.open()
        try await next.value.end()
        #expect(!use.isBusy)
    }

    /// Cancelled at every moment, before it waits, while it does and as its turn comes.
    @Test func cancellingLosesNoTurn() async throws {
        let use = AppUse()
        for round in 0..<300 {
            let first = try await use.turn(for: .keynote)
            let second = Task { try await use.turn(for: .keynote).end() }
            for _ in 0..<(round % 7) { await Task.yield() }
            let ending = Task { first.end() }
            if round % 2 == 0 { await Task.yield() }
            second.cancel()
            await ending.value
            _ = await second.result
            #expect(!use.isBusy, "\(round)")
        }
    }
}

extension ConvertServiceSuites {
    /// One conversion after another in the same app, the first of them stopped or given up on.
    @MainActor
    @Suite(.serialized)
    final class AppTurnTests {
        private let folder: URL
        private let out: URL
        private let settings = AppSettings.shared
        private let before: (SaveLocation, String, Bool, Bool)

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("AppTurn-\(UUID().uuidString)")
            out = folder.appendingPathComponent("out", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled, settings.convertUseWord)
            (settings.convertSaveLocation, settings.convertFolder) = (.folder, out.path)
            (settings.convertDropEnabled, settings.convertUseWord) = (true, true)
        }

        private func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled, settings.convertUseWord) = before
        }

        private func file(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            // Apple's are told by how a zip begins.
            if name.hasSuffix("png") { try writePNG(url) } else { try Data("PK\u{3}\u{4}words".utf8).write(to: url) }
            return url
        }

        private func waitUntil(_ condition: () -> Bool, _ location: SourceLocation = #_sourceLocation) async throws {
            #expect(try await eventually(condition), sourceLocation: location)
        }

        /// Word as its scripts see it. The first conversion is cut off and what closes its
        /// document waits for `latch`; the ones after it work.
        private final class FakeWord: Sendable {
            enum Event: Equatable { case opened(String), closing(String), closed(String), saved(String) }
            let latch = Latch()
            let isStopped: Bool
            private let events = Mutex<[Event]>([])
            var all: [Event] { events.withLock { $0 } }
            var opened: [String] { all.compactMap { if case .opened(let id) = $0 { id } else { nil } } }
            var isClosing: Bool { all.contains { if case .closing = $0 { true } else { false } } }

            init(isStopped: Bool) { self.isStopped = isStopped }

            private func note(_ event: Event) { events.withLock { $0.append(event) } }

            @Sendable func run(_ arguments: [String]) async -> String? {
                // What closes the documents: their id, and whether to quit.
                guard arguments.count > 2 else {
                    note(.closing(arguments[0]))
                    await latch.pass()
                    note(.closed(arguments[0]))
                    return ""
                }
                let id = arguments[5]
                note(.opened(id))
                if opened.count == 1 {
                    if isStopped { try? await Task.sleep(for: .seconds(600)) }
                    return nil
                }
                try? Data("made".utf8).write(to: URL(fileURLWithPath: arguments[1]))
                note(.saved(id))
                return "ok"
            }
        }

        /// The way a document really goes, up to the scripts for Word.
        @Test(.timeLimit(.minutes(2)), arguments: [true, false])
        func theNextWaitsUntilTheAppIsInOrder(isStopped: Bool) async throws {
            defer { cleanUp() }
            let word = FakeWord(isStopped: isStopped)
            try await ConvertApp.$installedForTesting.withValue([.word]) {
                try await ConvertApp.$foldersForTesting.withValue(folder.appendingPathComponent("apps")) {
                    try await AppUse.$current.withValue(AppUse()) {
                        try await Osascript.$standIn.withValue(word.run) { try await theNextWaits(for: word) }
                    }
                }
            }
        }

        private func theNextWaits(for word: FakeWord) async throws {
            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
            let letter = try file("Letter.docx")
            convert.stage([letter])
            convert.convert(to: .pdf)
            try await waitUntil { word.opened.count == 1 }
            if word.isStopped {
                convert.stop()
                #expect(convert.phase == .choosing)
            } else {
                // Given up on: macOS made it itself.
                await convert.job?.value
                convert.undo()
                try await waitUntil { convert.phase == .choosing }
                for name in try FileManager.default.contentsOfDirectory(atPath: out.path) {
                    try FileManager.default.removeItem(at: out.appendingPathComponent(name))
                }
            }
            try await waitUntil { word.isClosing }

            // The conversion has ended; Word is still busy with it, so an update waits.
            let first = try #require(word.opened.first)
            convert.convert(to: .pdf)
            try await Task.sleep(for: .milliseconds(200))
            #expect(convert.isConverting && word.opened.count == 1)
            convert.stop()
            try await Task.sleep(for: .milliseconds(100))
            #expect(!convert.isConverting && convert.isWorking && word.opened.count == 1)

            // What doesn't need Word isn't kept waiting.
            convert.dismiss()
            convert.stage([try file("photo.png")])
            convert.convert(to: .jpeg)
            await convert.job?.value
            #expect(convert.phase == .finished && convert.results.map(\.lastPathComponent) == ["photo.jpg"])
            #expect(convert.isWorking && word.opened.count == 1)

            // And then it runs, once, after the first is closed, and nothing closes it.
            convert.dismiss()
            convert.stage([letter])
            convert.convert(to: .pdf)
            try await Task.sleep(for: .milliseconds(100))
            #expect(word.all == [.opened(first), .closing(first)])
            await word.latch.open()
            await convert.job?.value
            let second = try #require(word.opened.last)
            #expect(word.all == [.opened(first), .closing(first), .closed(first), .opened(second), .saved(second)])
            #expect(convert.phase == .finished && convert.results.map(\.lastPathComponent) == ["Letter.pdf"])
            try await waitUntil { !convert.isWorking }
            // Nothing of either is left.
            let left = try FileManager.default.contentsOfDirectory(atPath: WordAutomation.folder.path)
            #expect(left.isEmpty, "\(left)")
        }

        /// In a batch, the file after one that was given up on.
        @Test(.timeLimit(.minutes(2))) func theNextFileWaitsToo() async throws {
            defer { cleanUp() }
            let word = FakeWord(isStopped: false)
            try await ConvertApp.$installedForTesting.withValue([.word]) {
                try await ConvertApp.$foldersForTesting.withValue(folder.appendingPathComponent("apps")) {
                    try await AppUse.$current.withValue(AppUse()) {
                        try await Osascript.$standIn.withValue(word.run) {
                            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 })
                            convert.stage([try file("a.docx"), try file("b.docx")])
                            convert.convert(to: .pdf)
                            try await waitUntil { word.isClosing }
                            try await Task.sleep(for: .milliseconds(200))
                            #expect(word.opened.count == 1)
                            await word.latch.open()
                            await convert.job?.value
                            #expect(word.opened.count == 2 && convert.results.map(\.lastPathComponent).contains("b.pdf"))
                            #expect(word.all.firstIndex(of: .closed(word.opened[0]))! < word.all.firstIndex(of: .opened(word.opened[1]))!)
                        }
                    }
                }
            }
        }

        /// How many files are in each app at once, and in all.
        private actor Apps {
            private var now: [ConvertApp: Int] = [:]
            private(set) var most = 0
            private(set) var visits: [String] = []
            func enter(_ app: ConvertApp, _ name: String) {
                now[app, default: 0] += 1
                most = max(most, now[app]!)
                visits.append(name)
            }
            func leave(_ app: ConvertApp) { now[app]! -= 1 }
        }

        /// Files of one kind that don't all need the app, whichever comes first.
        nonisolated static let mixed: [(names: [String], target: ConvertTarget, installed: Set<ConvertApp>)] = [
            (["a.xlsx", "b.numbers"], .csv, [.numbers]),
            (["a.txt", "b.pages"], .text, [.pages]),
            (["a.txt", "b.docx"], .pdf, [.pages]),
        ]

        @Test(.timeLimit(.minutes(2)), arguments: 0..<3, [false, true])
        func theOrderOfTheFilesDoesntMatter(which: Int, isAppFirst: Bool) async throws {
            defer { cleanUp() }
            let (names, target, installed) = Self.mixed[which]
            let files = try names.map(file)
            let needing = files[1].lastPathComponent, native = files[0].lastPathComponent
            let apps = Apps(), latch = Latch(), done = Noted<String>()
            try await ConvertApp.$installedForTesting.withValue(installed) {
                #expect(ConvertCatalog.app(for: files[0], to: target, useWord: true) == nil)
                #expect(ConvertCatalog.app(for: files[1], to: target, useWord: true) != nil)
                try await AppUse.$current.withValue(AppUse()) {
                    let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in 1 }, converter: { input, target, options, scratch, _ in
                        let name = input.lastPathComponent
                        if let app = ConvertCatalog.app(for: input, to: target, useWord: options.useWord) {
                            let turn = try await AppUse.current.turn(for: app)
                            defer { turn.end() }
                            await apps.enter(app, name)
                            let isFirst = await apps.visits.count == 1
                            if isFirst { try? await Task.sleep(for: .seconds(600)) }
                            // Stopped: put in order out of sight.
                            turn.cleanUp {
                                if isFirst { await latch.pass() }
                                await apps.leave(app)
                            }
                            try Task.checkCancellation()
                        }
                        done.add(name)
                        let made = scratch.appendingPathComponent(name).appendingPathExtension(target.fileExtension)
                        try Data("made".utf8).write(to: made)
                        return (made, nil)
                    })
                    convert.stage(isAppFirst ? files.reversed() : files)
                    convert.convert(to: target)
                    for _ in 0..<3_000 where await apps.visits.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                    try #require(await !apps.visits.isEmpty)
                    convert.stop()
                    done.clear()
                    // The other way round, so that what doesn't need the app is first once.
                    convert.dismiss()
                    convert.stage(isAppFirst ? files : files.reversed())
                    convert.convert(to: target)
                    if isAppFirst { try await waitUntil { done.all == [native] } }
                    try await Task.sleep(for: .milliseconds(100))
                    #expect(await apps.visits == [needing])
                    #expect(convert.isConverting)
                    await latch.open()
                    await convert.job?.value
                    #expect(await apps.visits == [needing, needing])
                    #expect(await apps.most == 1)
                    #expect(done.all == (isAppFirst ? [native, needing] : [needing, native]))
                    #expect(convert.phase == .finished && convert.results.count == 2)
                    try await waitUntil { !convert.isWorking }
                }
            }
        }
    }
}
