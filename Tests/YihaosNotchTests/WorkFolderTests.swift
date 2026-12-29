import AppKit
import Testing
@testable import YihaosNotch

/// Copies of people's files that a crash or a quit left behind go, and nothing else does.
/// Everything here is in a folder of the test's own.
@MainActor
final class WorkFolderTests {
    private let parent: URL
    private let files = FileManager.default

    init() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("Leftovers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        // Without the links on the way there.
        let path = try #require(realpath(made.path, nil))
        defer { free(path) }
        parent = URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    deinit { try? FileManager.default.removeItem(at: parent) }

    /// The number of a process that has ended.
    private func ended() throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        return process.processIdentifier
    }

    @discardableResult
    private func write(_ name: String, in folder: URL) throws -> URL {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try Data("words".utf8).write(to: file)
        return file
    }

    private func exists(_ url: URL) -> Bool { (try? files.attributesOfItem(atPath: url.path)) != nil }

    private func age(_ urls: URL..., days: Double) throws {
        for url in urls {
            try files.setAttributes([.modificationDate: Date.now.addingTimeInterval(-days * 86400)], ofItemAtPath: url.path)
        }
    }

    // MARK: The temporary folder

    /// So that a launch after a crash can tell that it's over.
    @Test func aConversionsFolderSaysWhoseItIs() async throws {
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let picture = parent.appendingPathComponent("in.png")
        try #require(image.representation(using: .png, properties: [:])).write(to: picture)
        let own = "\(WorkFolder.convert.prefix)\(getpid())-"
        let outcome = await ConvertService.run([picture], to: .pdf, combining: false,
                                               options: .init(useWord: false), destination: .folder, folder: parent.path,
                                               sizer: { _ in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
            return names.contains { $0.hasPrefix(own) } ? 1 : 0
        }) { _, _ in }
        #expect(outcome.converted == 1 && outcome.bytesBefore == 1)
    }

    @Test(arguments: [WorkFolder.ask.prefix, WorkFolder.convert.prefix])
    func whatACrashLeftGoesAtTheNextLaunch(_ prefix: String) async throws {
        let kind = WorkFolder(prefix: prefix)
        let left = try kind.make(in: parent, process: ended())
        let outside = try write("theirs.txt", in: parent.appendingPathComponent("elsewhere"))
        try write("a.txt", in: left.appendingPathComponent("0"))
        try files.createSymbolicLink(at: left.appendingPathComponent("link"), withDestinationURL: outside.deletingLastPathComponent())
        // In use by this copy, and by another, however long ago they were made.
        let own = try kind.make(in: parent), other = try kind.make(in: parent, process: getppid())
        try age(own, other, days: 30)
        await kind.sweep(parent)
        #expect(!exists(left))
        for kept in [own, other, outside] { #expect(exists(kept)) }
    }

    @Test func whatIsntSurelyOursStays() async throws {
        let gone = try ended()
        let prefix = WorkFolder.convert.prefix, id = UUID().uuidString
        let names = ["\(prefix)\(gone)", "\(prefix)\(gone)-notes", "\(prefix)\(gone)-\(id)-2", "\(prefix)+\(gone)-\(id)",
                     "\(prefix)0-\(id)", "\(prefix)-\(gone)-\(id)", "\(prefix)99999999999-\(id)", "\(prefix)mine",
                     "My \(prefix)\(gone)-\(id)"]
        for name in names { try write("a.txt", in: parent.appendingPathComponent(name)) }
        // A file and a link with such a name.
        let file = try write("\(prefix)\(gone)-\(UUID().uuidString)", in: parent)
        let link = parent.appendingPathComponent("\(prefix)\(gone)-\(UUID().uuidString)")
        let target = parent.appendingPathComponent("elsewhere")
        let theirs = try write("theirs.txt", in: target)
        try files.createSymbolicLink(at: link, withDestinationURL: target)
        await WorkFolder.convert.sweep(parent, now: .now.addingTimeInterval(90 * 86400))
        for name in names { #expect(exists(parent.appendingPathComponent(name)), "\(name)") }
        for kept in [file, link, theirs] { #expect(exists(kept)) }
    }

    /// Up to 1.16.0 they didn't say whose they were: one of those may still be running. An
    /// identifier can begin with digits only, which isn't a process.
    @Test func olderOnesGoOnlyWhenNothingInThemIsRecent() async throws {
        func make(_ id: String = UUID().uuidString) throws -> (folder: URL, file: URL) {
            let folder = parent.appendingPathComponent(WorkFolder.convert.prefix + id)
            return (folder, try write("a.pdf", in: folder.appendingPathComponent("0")))
        }
        let old = try make(), new = try make("12345678" + UUID().uuidString.dropFirst(8)), busy = try make()
        try age(old.file, old.file.deletingLastPathComponent(), old.folder, days: 2)
        try age(busy.file.deletingLastPathComponent(), busy.folder, days: 2)
        await WorkFolder.convert.sweep(parent)
        #expect(!exists(old.folder))
        #expect(exists(new.file) && exists(busy.file))
    }

    @Test func quittingRemovesOnlyThisCopysOwn() throws {
        let own = try WorkFolder.convert.make(in: parent), other = try WorkFolder.convert.make(in: parent, process: getppid())
        try write("film.mp4", in: own.appendingPathComponent("0"))
        let asked = try WorkFolder.ask.make(in: parent)
        WorkFolder.convert.removeOwn(in: parent)
        #expect(!exists(own) && exists(other) && exists(asked))
    }

    // MARK: The apps' folders

    private func folder(_ app: ConvertApp) -> URL { parent.appendingPathComponent(app.name, isDirectory: true) }

    private func sweepApps(running: ConvertApp? = nil, days: Double = 2) async {
        let parent = parent
        await ConvertApp.sweep(folder: { parent.appendingPathComponent($0.name, isDirectory: true) },
                               isRunning: { $0 == running }, now: .now.addingTimeInterval(days * 86400))
    }

    @Test func copiesLeftInAnAppsFolderGo() async throws {
        let gone = try ended()
        let copy = try write("\(UUID().uuidString).docx", in: folder(.word))
        ConvertApp.markStaged(copy, process: gone)
        // As Pages gets it: the copy keeps its date, in a folder of its own.
        let job = folder(.pages).appendingPathComponent(UUID().uuidString)
        try age(write("Letter.pages", in: job), days: 400)
        try files.createDirectory(at: job.appendingPathComponent("out"), withIntermediateDirectories: true)
        ConvertApp.markStaged(job, process: gone)
        await sweepApps(days: 0.5)
        #expect(exists(copy) && exists(job))
        await sweepApps(running: .word)
        #expect(exists(copy) && !exists(job))
        await sweepApps()
        #expect(!exists(copy) && exists(folder(.word)))
    }

    /// Quit during a conversion, the app finishes it by itself, and nothing says of the result
    /// whether someone has had it open since. So it stays, whenever it was written, and so does
    /// anything else beside the copy, which goes.
    @Test(arguments: [30, 240, 340, 3660] as [Double]) func whatWasMadeAfterQuittingStays(after seconds: Double) async throws {
        let gone = try ended(), id = UUID().uuidString, staged = Date.now.addingTimeInterval(-2 * 86400)
        let copy = try write("\(id).docx", in: folder(.word))
        try files.setAttributes([.modificationDate: staged.addingTimeInterval(-1)], ofItemAtPath: copy.path)
        ConvertApp.markStaged(copy, process: gone, at: staged)
        let beside = try ["\(id)-out.pdf", "\(id)-out.pptx", "\(id)-out.pdf.bak", "\(id)-out.txt", "\(id)-out."].map { name in
            let file = try write(name, in: folder(.word))
            try files.setAttributes([.modificationDate: staged.addingTimeInterval(seconds)], ofItemAtPath: file.path)
            return file
        }
        await sweepApps(days: 0)
        #expect(!exists(copy))
        for file in beside { #expect(exists(file), "\(file.lastPathComponent)") }
        // Nor later, without the copy.
        await sweepApps(days: 30)
        for file in beside { #expect(exists(file), "\(file.lastPathComponent)") }
    }

    @Test func copiesThatMayBeSomeonesStay() async throws {
        let gone = try ended()
        func copy(_ name: String = "\(UUID().uuidString).docx", marked process: Int32? = nil) throws -> URL {
            let file = try write(name, in: folder(.word))
            if let process { ConvertApp.markStaged(file, process: process) }
            return file
        }
        // In use, by this copy of the app and by another.
        let own = try copy(marked: getpid()), other = try copy(marked: getppid())
        // Without a note there's no telling whether it has been written in.
        let unmarked = try copy(), stranger = try copy("Letter.docx", marked: gone)
        // Written in since, in place and by putting another in its place.
        let edited = try copy(marked: gone), replaced = try copy(marked: gone)
        for file in [edited, replaced] {
            try Data("more words".utf8).write(to: file, options: file == replaced ? .atomic : [])
            try files.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: file.path)
        }
        // The same inside a folder, and one with something made in it.
        let job = folder(.pages).appendingPathComponent(UUID().uuidString)
        let letter = try write("Letter.pages", in: job)
        ConvertApp.markStaged(job, process: gone)
        try files.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: letter.path)
        await sweepApps()
        for kept in [own, other, unmarked, stranger, edited, replaced, letter] { #expect(exists(kept)) }
    }

    /// What a launch leaves alone, the next conversion does too, however old it is.
    @Test func theNextConversionLeavesThemAsWell() async throws {
        let gone = try ended(), id = { UUID().uuidString }
        func copy(_ name: String, marked process: Int32?) throws -> URL {
            let file = try write(name, in: folder(.word))
            if let process { ConvertApp.markStaged(file, process: process, at: .now.addingTimeInterval(-2 * 86400)) }
            return file
        }
        // Written in half an hour ago, in use by this copy and by another, without a note, and
        // not one of ours.
        let edited = try copy("\(id()).docx", marked: gone)
        try age(edited, days: 0.02)
        let own = try copy("\(id()).docx", marked: getpid()), other = try copy("\(id()).docx", marked: getppid())
        let unmarked = try copy("\(id())-out.pdf", marked: nil), stranger = try copy("Letter.docx", marked: gone)
        // A folder with something in it that was written in since, and one that can't be read.
        let job = folder(.word).appendingPathComponent(id()), locked = folder(.word).appendingPathComponent(id())
        let letter = try write("Letter.pages", in: job), hidden = try write("Letter.pages", in: locked.appendingPathComponent("out"))
        for folder in [job, locked] { ConvertApp.markStaged(folder, process: gone, at: .now.addingTimeInterval(-2 * 86400)) }
        try age(letter, days: 1)
        try age(hidden, days: 3)
        try age(own, other, unmarked, stranger, job, locked, days: 3)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: hidden.deletingLastPathComponent().path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hidden.deletingLastPathComponent().path) }
        // And one that really was left behind.
        let left = try copy("\(id()).docx", marked: gone)
        try age(left, days: 3)

        await sweepApps(days: 0)
        #expect(!exists(left))
        for _ in 0..<2 {
            try ConvertApp.prepare(folder(.word))
            for kept in [edited, own, other, unmarked, stranger, letter, locked] { #expect(exists(kept), "\(kept.lastPathComponent)") }
        }
        // Gone through by a later launch, once whoever has it is done.
        ConvertApp.markStaged(own, process: gone, at: .now.addingTimeInterval(-2 * 86400))
        await sweepApps(days: 0)
        #expect(!exists(own) && exists(edited))
    }

    /// Locked in Finder: the copy for the app isn't, so it can be removed, right away or by a later
    /// launch. The original stays locked, and so does what a link inside it leads to.
    @Test func aLockedDocumentsCopyCanBeRemoved() async throws {
        func lock(_ locked: Bool, _ items: URL...) throws {
            for item in items { try files.setAttributes([.immutable: locked], ofItemAtPath: item.path) }
        }
        func isLocked(_ item: URL) throws -> Bool { try files.attributesOfItem(atPath: item.path)[.immutable] as? Bool == true }
        let from = parent.appendingPathComponent("from"), letter = try write("Letter.docx", in: from), other = try write("Other.txt", in: from)
        // A document that's a folder.
        let pages = from.appendingPathComponent("Letter.pages"), index = try write("Index.zip", in: pages.appendingPathComponent("Data"))
        let link = pages.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: other)
        let data = index.deletingLastPathComponent()
        // One FileManager doesn't list.
        let unlisted = try write("._notes.txt", in: data)
        try lock(true, letter, other, index, unlisted, data, pages)
        defer { try? lock(false, letter, other, pages, data, index, unlisted) }

        let work = folder(.word), id = { UUID().uuidString }, gone = try ended()
        try ConvertApp.prepare(work)
        let copies: [(URL, (URL) throws -> Void)] = [
            (work.appendingPathComponent("\(id()).docx"), { try WordAutomation.copy(letter, to: $0) }),
            (work.appendingPathComponent("\(id()).docx"), { try ConvertApp.copy(letter, to: $0) }),
            (work.appendingPathComponent("\(id()).pages"), { try ConvertApp.copy(pages, to: $0) }),
        ]
        for (copy, make) in copies {
            try make(copy)
            #expect(try !isLocked(copy))
            try files.removeItem(at: copy)
            try make(copy)
            ConvertApp.markStaged(copy, process: gone)
        }
        await sweepApps(days: 2)
        for (copy, _) in copies { #expect(!exists(copy), "\(copy.pathExtension)") }
        #expect(try [letter, other, pages, data, index, unlisted].allSatisfy(isLocked))
    }

    @Test func anAppsFolderThatIsALinkIsLeftAlone() async throws {
        let elsewhere = parent.appendingPathComponent("elsewhere")
        let copy = try write("\(UUID().uuidString).xlsx", in: elsewhere)
        ConvertApp.markStaged(copy, process: try ended())
        try files.createSymbolicLink(at: folder(.excel), withDestinationURL: elsewhere)
        // Nor a link in a real one.
        try files.createDirectory(at: folder(.word), withIntermediateDirectories: true)
        let link = folder(.word).appendingPathComponent(copy.lastPathComponent)
        try files.createSymbolicLink(at: link, withDestinationURL: copy)
        ConvertApp.markStaged(link, process: try ended())
        await sweepApps()
        #expect(exists(copy) && exists(link))
    }
}

extension ConvertServiceSuites {
    @MainActor
    @Suite(.serialized)
    struct QuittingTests {
        /// Quits while the conversion is being measured, which lasts until then.
        @Test(.timeLimit(.minutes(1))) func quittingStopsAConversion() async throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Quitting-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let settings = AppSettings.shared
            let before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
            defer {
                (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
                try? FileManager.default.removeItem(at: folder)
            }
            (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = (.folder, folder.path, true)
            let picture = folder.appendingPathComponent("in.png")
            let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            try #require(image.representation(using: .png, properties: [:])).write(to: picture)

            let convert = ConvertService(settings: settings, recycle: { _ in }, sizer: { _ in
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                return 0
            })
            convert.quitting()
            convert.stage([picture])
            convert.convert(to: .pdf)
            while !FileManager.default.fileExists(atPath: folder.appendingPathComponent("in.pdf").path) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(convert.job?.isCancelled == false)
            convert.quitting()
            #expect(convert.job?.isCancelled == true)
            await convert.job?.value
        }

        /// Its script closes the document by itself, which it couldn't if it were cut off.
        @Test func anotherAppIsLeftToFinish() {
            let slides = [URL(fileURLWithPath: "/tmp/a.pptx")], pictures = [URL(fileURLWithPath: "/tmp/a.png")]
            ConvertApp.$installedForTesting.withValue([.powerPoint]) {
                #expect(ConvertService.mayNeedApp(slides, for: .pdf))
                #expect(!ConvertService.mayNeedApp(pictures, for: .pdf))
            }
        }
    }
}
