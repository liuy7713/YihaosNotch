import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// Which formats a drop offers, and how results are named.
struct ConvertCatalogTests {
    private func urls(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/tmp/\($0)") } }

    @Test func kinds() {
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/IMG_1.HEIC")) == .image)
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/scan.pdf")) == .pdf)
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/essay.docx")) == .document)
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/notes.rtf")) == .document)
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/README.md")) == .markdown)
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/clip.mov")) == .movie)
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/Recording.MKV")) == .movie)
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/song.mp3")) == .audio)
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/archive.zip")) == nil)
        // An image to UTType, but not one ImageIO reads.
        #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/logo.svg")) == nil)
    }

    @Test func targetsLeaveOutTheFormatItsAlreadyIn() {
        #expect(ConvertCatalog.targets(for: urls("a.heic")) == [.jpeg, .png, .pdf, .text, .cutout])
        #expect(ConvertCatalog.targets(for: urls("a.jpg")) == [.png, .heic, .pdf, .text, .cutout])
        #expect(ConvertCatalog.targets(for: urls("a.docx")) == [.pdf, .text])
        #expect(ConvertCatalog.targets(for: urls("a.md")) == [.pdf, .word, .html])
        #expect(ConvertCatalog.targets(for: urls("a.mov")) == [.mp4, .m4a, .smallerVideo])
        #expect(ConvertCatalog.targets(for: urls("a.mp4")) == [.m4a, .smallerVideo])
        #expect(ConvertCatalog.targets(for: urls("a.mp3")) == [.m4a, .wav])
        #expect(ConvertCatalog.targets(for: urls("a.pdf")) == [.png, .jpeg, .text, .smallerPDF])
    }

    @Test func mixedDropsOfferWhatAllCanBecome() {
        // Several images and PDFs can become one PDF.
        #expect(ConvertCatalog.targets(for: urls("a.jpg", "b.pdf")) == [.jpeg, .png, .pdf, .text])
        #expect(ConvertCatalog.targets(for: urls("a.pdf", "b.pdf")).first == .pdf)
        #expect(ConvertCatalog.combines(urls("a.jpg", "b.heic"), into: .pdf))
        #expect(!ConvertCatalog.combines(urls("a.docx", "b.docx"), into: .pdf))
        #expect(ConvertCatalog.targets(for: urls("a.jpg", "b.mov")).isEmpty)
        #expect(ConvertCatalog.targets(for: urls("a.jpg", "b.zip")).isEmpty)
    }

    /// What many files can become is worked out by their extensions, which has to come to the
    /// same as asking each file: whichever apps there are, however the extensions are written,
    /// and with a key and a presentation that end alike.
    @Test func manyFilesBecomeWhatEachOfThemCan() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Catalog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var names = ["a.jpg", "b.JPG", "c.jpeg", "d.heic", "e.png", "f.pdf", "g.PDF", "h.docx", "i.md", "j.txt", "k.csv",
                     "l.xlsx", "m.ods", "n.pptx", "o.odp", "p.mov", "q.mkv", "r.mp3", "s.zip", "t", "u.svg", "v.numbers", "w.pages"]
            .map { folder.appendingPathComponent($0) }
        for (name, bytes) in [("talk.key", "PK"), ("secret.key", "--")] {
            names.append(folder.appendingPathComponent(name))
            try Data(bytes.utf8).write(to: names[names.count - 1])
        }
        func plainly(_ urls: [URL]) -> [ConvertTarget] {
            let kinds = urls.map(ConvertCatalog.kind(of:))
            guard let first = kinds[0], !kinds.contains(nil) else { return [] }
            let several = urls.count > 1
            return ConvertCatalog.targets(for: first, several: several).filter { target in
                let all = Swift.zip(urls, kinds).allSatisfy {
                    ConvertCatalog.available(ConvertCatalog.targets(for: $1!, several: several), for: $0).contains(target)
                }
                let already = urls.allSatisfy { url in
                    target.type.map { UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: $0) == true } ?? false
                }
                return all && (!already || (target == .pdf && several))
            }
        }
        var random = Seeded(state: 7)
        for apps in [[], [.keynote, .numbers, .pages], Set(ConvertApp.allCases)] as [Set<ConvertApp>] {
            ConvertApp.$installedForTesting.withValue(apps) {
                for _ in 0..<(everyCase ? 300 : 80) {
                    // Mostly of a few kinds, or hardly any would go together.
                    let some = names.shuffled(using: &random).prefix(.random(in: 1...3, using: &random))
                    let urls = (0..<Int.random(in: 1...6, using: &random)).map { _ in some.randomElement(using: &random)! }
                    let said = "\(urls.map(\.lastPathComponent)) with \(apps.map(\.name))"
                    let kinds = urls.map(ConvertCatalog.kind(of:))
                    #expect(ConvertCatalog.kinds(of: urls) == kinds, "\(said)")
                    #expect(ConvertCatalog.targets(for: urls) == plainly(urls), "\(said)")
                    #expect(ConvertCatalog.combines(urls, into: .pdf)
                        == (urls.count > 1 && kinds.allSatisfy { $0 == .image || $0 == .pdf }), "\(said)")
                    let needing = urls.filter { ConvertCatalog.missingApps(for: $0) != nil }.count
                    if needing > 1, needing < urls.count {
                        #expect(ConvertCatalog.refusal(for: urls)?.title == "Can't convert \(needing) of these files", "\(said)")
                    }
                }
            }
        }
    }

    @Test func knowsFilesKeptByOtherApps() {
        #expect(ConvertService.isInAnotherApp(URL(fileURLWithPath:
            "/Users/a/Library/Containers/com.tencent.xinWeChat/Data/Documents/photo.heic")))
        #expect(ConvertService.isInAnotherApp(URL(fileURLWithPath: "/Users/a/Library/Group Containers/x/y.pdf")))
        #expect(!ConvertService.isInAnotherApp(URL(fileURLWithPath: "/Users/a/Downloads/photo.heic")))
    }

    @Test func describesDrops() {
        #expect(ConvertCatalog.describe(urls("a.jpg", "b.heic", "c.png")) == "3 photos")
        #expect(ConvertCatalog.describe(urls("a.jpg", "b.pdf")) == "2 files")
        #expect(ConvertCatalog.describe(urls("Report.pdf")) == "Report.pdf")
    }

    @Test func explainsDropsThatCantGoTogether() {
        // Nothing convertible at all: held anyway, and it says so.
        #expect(ConvertCatalog.refusal(for: urls("Archive.zip"))
            == .init(title: "ZIP files aren't supported yet", detail: "Unzip it and drop the files inside."))
        #expect(ConvertCatalog.refusal(for: urls("a.zip", "b.dmg"))?.title == "These files aren't supported yet")
        #expect(ConvertCatalog.refusal(for: urls("a.dmg", "b.dmg"))?.title == "DMG files aren't supported yet")
        #expect(ConvertCatalog.refusal(for: urls("Show.ppsx"))?.detail
            == "It's a slide show. Open it in PowerPoint or Keynote and save a presentation (.pptx) first.")
        #expect(ConvertCatalog.refusal(for: urls("LICENSE"))?.title == "This file isn't supported yet")
        #expect(ConvertCatalog.refusal(for: urls("Safari.app"))?.title == "Apps can't be converted")
        #expect(ConvertCatalog.refusal(for: urls("LICENSE"))?.detail.hasPrefix("The notch converts photos") == true)
        // Fine together: no refusal.
        #expect(ConvertCatalog.refusal(for: urls("a.jpg", "b.pdf")) == nil)
        let mixed = ConvertCatalog.refusal(for: urls("a.jpg", "b.heic", "clip.mov"))
        #expect(mixed?.title == "Can't convert these together")
        #expect(mixed?.detail == "Photos and videos need different formats. Drop them separately.")
        let three = ConvertCatalog.refusal(for: urls("a.jpg", "clip.mov", "song.wav"))
        #expect(three?.detail == "They need different formats. Drop each kind separately.")
        let stray = ConvertCatalog.refusal(for: urls("a.jpg", "Archive.zip"))
        #expect(stray == .init(title: "Can't convert Archive.zip", detail: "Drop the photo on its own."))
        let strays = ConvertCatalog.refusal(for: urls("a.jpg", "b.jpg", "x.zip", "y.zip"))
        #expect(strays == .init(title: "Can't convert 2 of these files", detail: "Drop the 2 photos without them."))
        let mixedStray = ConvertCatalog.refusal(for: urls("a.jpg", "clip.mov", "x.zip"))
        #expect(mixedStray?.detail == "Drop the other files without it.")
    }

    @Test func saysFoldersCantBeConverted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(ConvertCatalog.refusal(for: [folder])
            == .init(title: "Folders can't be converted", detail: "Open it and drop the files inside."))
        #expect(ConvertCatalog.isFolder(folder))
        #expect(!ConvertCatalog.isFolder(URL(fileURLWithPath: "/tmp/missing-\(UUID().uuidString)")))
    }

    @Test func slidesAndSpreadsheetsNeedOffice() {
        ConvertApp.$installedForTesting.withValue([.powerPoint, .excel]) {
            #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/Deck.PPTX")) == .presentation)
            #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/old.ppt")) == .presentation)
            #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/Budget.xlsx")) == .spreadsheet)
            #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/old.xls")) == .spreadsheet)
            #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/data.csv")) == .spreadsheet)
            #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/show.ppsx")) == nil)
            #expect(ConvertCatalog.targets(for: urls("Deck.pptx")) == [.pdf, .png, .jpeg])
            #expect(ConvertCatalog.targets(for: urls("old.ppt")) == [.pdf, .png, .jpeg, .powerPoint])
            #expect(ConvertCatalog.targets(for: urls("Budget.xlsx")) == [.pdf, .csv])
            #expect(ConvertCatalog.targets(for: urls("old.xls")) == [.pdf, .excel, .csv])
            #expect(ConvertCatalog.targets(for: urls("data.csv")) == [.pdf, .excel])
            #expect(ConvertCatalog.targets(for: urls("a.pptx", "b.pptx")) == [.pdf, .png, .jpeg])
            #expect(ConvertCatalog.describe(urls("a.pptx", "b.ppt")) == "2 presentations")
            // Both can become PDF.
            #expect(ConvertCatalog.targets(for: urls("Deck.pptx", "Budget.xlsx")) == [.pdf])
            #expect(ConvertCatalog.refusal(for: urls("Deck.pptx", "clip.mov"))?.detail
                == "Presentations and videos need different formats. Drop them separately.")
            // Keynote and Numbers files need their own apps.
            #expect(ConvertCatalog.targets(for: urls("Talk.key")).isEmpty)
            #expect(ConvertCatalog.refusal(for: urls("Talk.key"))
                == .init(title: "Can't convert Talk.key", detail: "Converting Keynote files needs Keynote."))
            #expect(ConvertCatalog.refusal(for: urls("Budget.numbers"))?.detail == "Converting Numbers files needs Numbers.")
        }
        ConvertApp.$installedForTesting.withValue([]) {
            // An .xlsx still becomes CSV; the rest needs an app. CSV is text then.
            #expect(ConvertCatalog.targets(for: urls("Budget.xlsx")) == [.csv])
            #expect(ConvertCatalog.targets(for: urls("old.xls")).isEmpty)
            #expect(ConvertCatalog.targets(for: urls("Deck.pptx")).isEmpty)
            #expect(ConvertCatalog.kind(of: URL(fileURLWithPath: "/a/data.csv")) == .document)
            #expect(ConvertCatalog.refusal(for: urls("Deck.pptx"))
                == .init(title: "Can't convert Deck.pptx", detail: "Converting slides needs Microsoft PowerPoint or Keynote."))
            #expect(ConvertCatalog.refusal(for: urls("old.xls"))
                == .init(title: "Can't convert old.xls", detail: "Converting XLS files needs Microsoft Excel or Numbers."))
            #expect(ConvertCatalog.refusal(for: urls("a.ppt", "b.ppt"))?.title == "Can't convert these files")
            #expect(ConvertCatalog.refusal(for: urls("Deck.pptx", "a.zip"))
                == .init(title: "Can't convert Deck.pptx", detail: "Converting slides needs Microsoft PowerPoint or Keynote."))
            // Only Excel opens .ods: that's what both need.
            #expect(ConvertCatalog.refusal(for: urls("a.ods", "b.xls"))?.detail
                == "Converting these spreadsheets needs Microsoft Excel.")
            #expect(ConvertCatalog.refusal(for: urls("a.odp"))?.detail == "Converting ODP files needs Microsoft PowerPoint.")
            #expect(ConvertCatalog.refusal(for: urls("a.pptx", "b.xls"))?.detail
                == "Converting them needs Microsoft PowerPoint or Keynote, and Microsoft Excel or Numbers.")
            #expect(ConvertCatalog.refusal(for: urls("a.jpg", "b.ppt"))?.title == "Can't convert b.ppt")
            #expect(ConvertCatalog.refusal(for: urls("Budget.xlsx")) == nil)
            #expect(ConvertCatalog.refusal(for: urls("Letter.pages"))?.detail == "Converting Pages files needs Pages.")
            #expect(ConvertCatalog.refusal(for: urls("a.key", "b.key"))?.detail == "Converting Keynote files needs Keynote.")
            // Word files fall back to macOS's text system.
            #expect(ConvertCatalog.targets(for: urls("Letter.docx")) == [.pdf, .text])
        }
    }

    @Test func keynoteNumbersAndPagesStandInForOffice() {
        ConvertApp.$installedForTesting.withValue([.keynote, .numbers, .pages]) {
            let file = { (name: String) in URL(fileURLWithPath: "/tmp/\(name)") }
            #expect(ConvertCatalog.kind(of: file("Talk.key")) == .presentation)
            #expect(ConvertCatalog.kind(of: file("Budget.numbers")) == .spreadsheet)
            #expect(ConvertCatalog.kind(of: file("Letter.pages")) == .document)
            #expect(ConvertCatalog.kind(of: file("data.csv")) == .spreadsheet)
            #expect(ConvertCatalog.targets(for: urls("Talk.key")) == [.pdf, .png, .jpeg, .powerPoint])
            #expect(ConvertCatalog.targets(for: urls("Deck.pptx")) == [.pdf, .png, .jpeg])
            #expect(ConvertCatalog.targets(for: urls("Budget.numbers")) == [.pdf, .excel, .csv])
            #expect(ConvertCatalog.targets(for: urls("Budget.xlsx")) == [.pdf, .csv])
            #expect(ConvertCatalog.targets(for: urls("Letter.pages")) == [.pdf, .word, .text])
            #expect(ConvertCatalog.targets(for: urls("Talk.key", "Deck.pptx")) == [.pdf, .png, .jpeg, .powerPoint])
            #expect(ConvertCatalog.describe(urls("Talk.key", "Deck.ppt")) == "2 presentations")
            // Keynote can't open OpenDocument slides, nor Numbers OpenDocument sheets.
            #expect(ConvertCatalog.targets(for: urls("a.odp")).isEmpty)
            #expect(ConvertCatalog.targets(for: urls("a.ods")).isEmpty)
            #expect(ConvertCatalog.refusal(for: urls("a.ods"))?.detail == "Converting ODS files needs Microsoft Excel.")

            #expect(ConvertCatalog.app(for: file("Deck.pptx"), to: .pdf, useWord: true) == .keynote)
            #expect(ConvertCatalog.app(for: file("Talk.key"), to: .powerPoint, useWord: false) == .keynote)
            #expect(ConvertCatalog.app(for: file("old.xls"), to: .csv, useWord: true) == .numbers)
            #expect(ConvertCatalog.app(for: file("Budget.xlsx"), to: .csv, useWord: true) == nil)
            #expect(ConvertCatalog.app(for: file("Budget.numbers"), to: .csv, useWord: true) == .numbers)
            // Pages for Word files when the setting allows; the text system otherwise.
            #expect(ConvertCatalog.app(for: file("Letter.docx"), to: .pdf, useWord: true) == .pages)
            #expect(ConvertCatalog.app(for: file("Letter.doc"), to: .word, useWord: true) == .pages)
            #expect(ConvertCatalog.app(for: file("Letter.docx"), to: .pdf, useWord: false) == nil)
            #expect(ConvertCatalog.app(for: file("Letter.docx"), to: .text, useWord: true) == nil)
            #expect(ConvertCatalog.app(for: file("notes.rtf"), to: .pdf, useWord: true) == nil)
            #expect(ConvertCatalog.app(for: file("README.md"), to: .pdf, useWord: true) == nil)
            // Its own files always go through Pages, setting or not.
            #expect(ConvertCatalog.app(for: file("Letter.pages"), to: .text, useWord: false) == .pages)
        }
        // Office first, when both are there.
        ConvertApp.$installedForTesting.withValue(Set(ConvertApp.allCases)) {
            let file = { (name: String) in URL(fileURLWithPath: "/tmp/\(name)") }
            #expect(ConvertCatalog.app(for: file("Deck.pptx"), to: .pdf, useWord: true) == .powerPoint)
            #expect(ConvertCatalog.app(for: file("old.xls"), to: .pdf, useWord: true) == .excel)
            #expect(ConvertCatalog.app(for: file("Letter.docx"), to: .pdf, useWord: true) == .word)
            #expect(ConvertCatalog.app(for: file("Talk.key"), to: .pdf, useWord: true) == .keynote)
            #expect(ConvertCatalog.app(for: file("Budget.numbers"), to: .excel, useWord: true) == .numbers)
            #expect(ConvertCatalog.targets(for: urls("a.odp")) == [.pdf, .png, .jpeg, .powerPoint])
        }
    }

    @Test func aPrivateKeyIsntAPresentation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = folder.appendingPathComponent("server.key")
        try "-----BEGIN PRIVATE KEY-----\n".write(to: key, atomically: true, encoding: .utf8)
        let deck = folder.appendingPathComponent("Talk.key")
        try Data("PK\u{3}\u{4}".utf8).write(to: deck)
        let package = folder.appendingPathComponent("Old.key")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        #expect(ConvertCatalog.kind(of: key) == nil)
        #expect(ConvertCatalog.kind(of: deck) == .presentation)
        #expect(ConvertCatalog.kind(of: package) == .presentation)
    }

    @Test func spotsPasswordProtectedFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // An encrypted .docx is a compound file, not a zip.
        let locked = folder.appendingPathComponent("Locked.docx")
        try Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0, 0]).write(to: locked)
        #expect(ConvertApp.isPasswordProtected(locked))
        let open = folder.appendingPathComponent("Open.pptx")
        try Data("PK\u{3}\u{4}rest".utf8).write(to: open)
        #expect(!ConvertApp.isPasswordProtected(open))
        // A Keynote package with a password verifier inside.
        let package = folder.appendingPathComponent("Locked.key")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        #expect(!ConvertApp.isPasswordProtected(package))
        try Data().write(to: package.appendingPathComponent(".iwpv2"))
        #expect(ConvertApp.isPasswordProtected(package))
        // Single-file documents are zips: the verifier is an entry.
        let zipped = folder.appendingPathComponent("Locked.numbers")
        let plain = folder.appendingPathComponent("Plain.pages")
        try zip([".iwpv2": "x", "Index/Document.iwa": "y"], to: zipped)
        try zip(["Index/Document.iwa": "y"], to: plain)
        #expect(ConvertApp.isPasswordProtected(zipped))
        #expect(!ConvertApp.isPasswordProtected(plain))
        #expect(!ConvertApp.isPasswordProtected(folder.appendingPathComponent("Missing.key")))
    }

    /// A zip of these files, made with the system's `zip`.
    private func zip(_ files: [String: String], to url: URL) throws {
        let source = url.deletingPathExtension().appendingPathExtension("parts")
        for (name, text) in files {
            let file = source.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = source
        process.arguments = ["-qr", url.path, "."]
        try process.run()
        process.waitUntilExit()
    }

    @Test func namesBatchFoldersByTheNewFormat() {
        #expect(ConvertCatalog.folderName(for: .jpeg) == "Converted to JPEG")
        #expect(ConvertCatalog.folderName(for: .m4a) == "Converted to M4A")
        #expect(ConvertCatalog.folderName(for: .cutout) == "Without background")
        #expect(ConvertCatalog.folderName(for: .smallerVideo) == "Smaller videos")
    }

    @Test func soundFromAVideoSaysWhatItIs() {
        #expect(ConvertTarget.m4a.label(fromVideo: true) == "Sound only (M4A)")
        #expect(ConvertTarget.m4a.label() == "M4A")
    }

    @Test func savesNextToOriginalsOnlyWhereItMakesSense() {
        #expect(!ConvertService.isUnsuitableFolder(URL(fileURLWithPath: "/Users/a/Documents")))
        #expect(ConvertService.isUnsuitableFolder(
            URL(fileURLWithPath: "/Users/a/Library/Containers/com.tencent.xinWeChat/Data/Files")))
        #expect(ConvertService.isUnsuitableFolder(FileManager.default.temporaryDirectory))
        #expect(ConvertService.isUnsuitableFolder(URL(fileURLWithPath: "/Applications/Some.app/Contents/Resources")))
    }

    @Test func namesNeverReplaceAFile() {
        let folder = URL(fileURLWithPath: "/out")
        var taken: Set<String> = []
        let exists: (URL) -> Bool = { taken.contains($0.lastPathComponent) }
        #expect(OutputNaming.available(base: "Photo", ext: "jpg", in: folder, exists: exists).lastPathComponent == "Photo.jpg")
        taken = ["Photo.jpg", "Photo 2.jpg"]
        #expect(OutputNaming.available(base: "Photo", ext: "jpg", in: folder, exists: exists).lastPathComponent == "Photo 3.jpg")
        taken = ["Pages"]
        #expect(OutputNaming.available(base: "Pages", ext: "", in: folder, exists: exists).lastPathComponent == "Pages 2")
        #expect(OutputNaming.available(base: "v1.2 notes", ext: "pdf", in: folder, exists: { _ in false })
            .lastPathComponent == "v1.2 notes.pdf")
    }
}
