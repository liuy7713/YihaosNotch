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
        #expect(ConvertCatalog.targets(for: urls("a.heic")) == [.jpeg, .png, .pdf])
        #expect(ConvertCatalog.targets(for: urls("a.jpg")) == [.png, .heic, .pdf])
        #expect(ConvertCatalog.targets(for: urls("a.docx")) == [.pdf, .text])
        #expect(ConvertCatalog.targets(for: urls("a.md")) == [.pdf, .word, .html])
        #expect(ConvertCatalog.targets(for: urls("a.mov")) == [.mp4, .m4a])
        #expect(ConvertCatalog.targets(for: urls("a.mp4")) == [.m4a])
        #expect(ConvertCatalog.targets(for: urls("a.mp3")) == [.m4a, .wav])
        #expect(ConvertCatalog.targets(for: urls("a.pdf")) == [.png, .jpeg, .text, .smallerPDF])
    }

    @Test func mixedDropsOfferWhatAllCanBecome() {
        // Several images and PDFs can become one PDF.
        #expect(ConvertCatalog.targets(for: urls("a.jpg", "b.pdf")) == [.jpeg, .png, .pdf])
        #expect(ConvertCatalog.targets(for: urls("a.pdf", "b.pdf")).first == .pdf)
        #expect(ConvertCatalog.combines(urls("a.jpg", "b.heic"), into: .pdf))
        #expect(!ConvertCatalog.combines(urls("a.docx", "b.docx"), into: .pdf))
        #expect(ConvertCatalog.targets(for: urls("a.jpg", "b.mov")).isEmpty)
        #expect(ConvertCatalog.targets(for: urls("a.jpg", "b.zip")).isEmpty)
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

struct MarkdownHTMLTests {
    @Test func blocksNestAsWritten() {
        let html = MarkdownHTML.body("""
            # Title
            Some **bold** and *it*.

            - one
            - two
              1. nested

            > quote

            ```swift
            let x = 1 < 2
            ```
            """, base: nil)
        #expect(html.contains("<h1>Title</h1>"))
        #expect(html.contains("<strong>bold</strong>"))
        #expect(html.contains("<em>it</em>"))
        #expect(html.contains("<li><p>two</p>\n<ol>\n<li><p>nested</p>\n</li>\n</ol>\n</li>"))
        #expect(html.contains("<blockquote>\n<p>quote</p>"))
        #expect(html.contains("<pre><code class=\"language-swift\">let x = 1 &lt; 2\n</code></pre>"))
    }

    @Test func tablesKeepHeadersAndAlignment() {
        let html = MarkdownHTML.body("""
            | Name | Count |
            |:-----|------:|
            | a    | 1     |
            """, base: nil)
        #expect(html.contains("<th>Name</th>"))
        #expect(html.contains("<th style=\"text-align: right\">Count</th>"))
        #expect(html.contains("<td style=\"text-align: right\">1</td>"))
    }

    @Test func webImagesCanBeLeftOut() {
        let markdown = "![chart](https://example.com/c.png) ![local](pic.png)"
        let base = URL(fileURLWithPath: "/tmp/")
        let offline = MarkdownHTML.body(markdown, base: base, remoteImages: false)
        #expect(!offline.contains("example.com"))
        #expect(offline.contains("chart"))
        #expect(offline.contains("src=\"file:///tmp/pic.png\""))
        #expect(MarkdownHTML.body(markdown, base: base).contains("src=\"https://example.com/c.png\""))
    }

    @Test func onlyPicturesInTheDocumentsFolderGoAlong() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("Doc", isDirectory: true)
        let elsewhere = root.appendingPathComponent("Private", isDirectory: true)
        for folder in [document.appendingPathComponent("sub"), elsewhere] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for url in [document.appendingPathComponent("pic.png"), document.appendingPathComponent("sub/inner.png"),
                    elsewhere.appendingPathComponent("secret.png")] {
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: url)
        }
        // A link inside the folder to a picture outside it doesn't count as inside.
        try FileManager.default.createSymbolicLink(at: document.appendingPathComponent("link.png"),
                                                   withDestinationURL: elsewhere.appendingPathComponent("secret.png"))
        let markdown = """
            ![adjacent](pic.png) ![nested](sub/inner.png) ![up](../Private/secret.png) \
            ![absolute](\(elsewhere.path)/secret.png) ![linked](link.png)
            """
        let html = MarkdownHTML.document(markdown, title: "Doc", base: document, remoteImages: false)
        #expect(html.contains("pic.png\" alt=\"adjacent\""))
        #expect(html.contains("sub/inner.png\" alt=\"nested\""))
        #expect(!html.contains("secret"))
        #expect(!html.contains("link.png"))
        #expect(html.contains("up") && html.contains("absolute") && html.contains("linked"))

        // What reaches Word: copies of the two, and no other file reference at all,
        // even one that got past the page.
        let leaked = html + "<img src=\"\(elsewhere.appendingPathComponent("secret.png").absoluteString)\" alt=\"sneaky\">"
        let (page, copies) = WordAutomation.localImages(in: leaked, base: document) { "copy-\($0).\($1.pathExtension)" }
        #expect(Set(copies.map(\.from.lastPathComponent)) == ["pic.png", "inner.png"])
        #expect(!page.contains("file://"))
        #expect(page.contains("sneaky"))
        #expect(page.contains("src=\"copy-0.png\"") && page.contains("src=\"copy-1.png\""))
    }

    /// An ampersand in the picture's name and its folder: it still goes along, and one
    /// outside the folder still doesn't.
    @Test func picturesWithAnAmpersandGoAlong() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("R&D", isDirectory: true)
        let elsewhere = root.appendingPathComponent("Q&A", isDirectory: true)
        for folder in [document, elsewhere] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for url in [document.appendingPathComponent("R&D.png"), elsewhere.appendingPathComponent("x&y.png")] {
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: url)
        }
        let html = MarkdownHTML.document("![chart](R&D.png) ![other](../Q&A/x&y.png)", title: "Doc", base: document,
                                         remoteImages: false)
        let (page, copies) = WordAutomation.localImages(in: html, base: document) { "copy-\($0).\($1.pathExtension)" }
        #expect(copies.map(\.from.lastPathComponent) == ["R&D.png"])
        #expect(page.contains("src=\"copy-0.png\" alt=\"chart\""))
        #expect(!page.contains("file://") && !page.contains("x&"))
        #expect(MarkdownHTML.unescape(MarkdownHTML.escape("a&amp;<b> \"&\"")) == "a&amp;<b> \"&\"")
    }

    @Test func escapesText() {
        #expect(MarkdownHTML.body("a <script> & \"b\"", base: nil).contains("a &lt;script&gt; &amp; &quot;b&quot;"))
    }

    @Test func offlineHTMLLosesWhatWouldLoad() {
        let html = """
            <link rel="stylesheet" href="https://x.com/a.css"><script>alert(1)</script>
            <img src="https://x.com/a.png"><img src="local.png"><div style="background: url('https://x.com/b.png')">t</div>
            """
        let offline = TextSystem.offline(html)
        #expect(!offline.contains("x.com"))
        #expect(!offline.contains("alert"))
        #expect(offline.contains("local.png"))
    }
}

/// Real conversions on small files made on the spot.
struct ConversionTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ConvertTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// A 60×40 PNG, transparent on the right half, rotated by its orientation tag.
    private func makePNG(_ name: String, orientation: Int = 1) throws -> URL {
        let context = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!,
                                   [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func pixelSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }

    @Test func imageToJPEGTurnsUprightAndFillsTransparency() async throws {
        let input = try makePNG("turned.png", orientation: 6)
        let out = folder.appendingPathComponent("turned.jpg")
        try await Converters.image(input, to: .jpeg, stripLocation: true, out: out)
        #expect(pixelSize(out) == CGSize(width: 40, height: 60))
        let source = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = try #require(image.dataProvider?.data as Data?)
        // Where it was transparent is now white, not black.
        #expect(data.prefix(3).allSatisfy { $0 > 200 } || data.suffix(4).prefix(3).allSatisfy { $0 > 200 })
    }

    @Test func bigBatchesGoInOneFolder() async throws {
        let destination = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        func convert(_ count: Int, prefix: String) async throws -> ConvertService.Outcome {
            let files = try (1...count).map { try makePNG("\(prefix)\($0).png") }
            return await ConvertService.run(files, to: .jpeg, combining: false, options: .init(),
                                            destination: .folder, folder: destination.path) { _, _ in }
        }
        let few = try await convert(ConvertService.looseLimit, prefix: "few")
        #expect(few.converted == ConvertService.looseLimit)
        #expect(few.made.count == ConvertService.looseLimit)
        #expect(few.made.allSatisfy { $0.pathExtension == "jpg" && $0.deletingLastPathComponent().path == destination.path })

        let many = try await convert(ConvertService.looseLimit + 1, prefix: "many")
        #expect(many.converted == ConvertService.looseLimit + 1)
        let saved = try #require(many.made.first)
        #expect(many.made.count == 1)
        #expect(saved.lastPathComponent == "Converted to JPEG")
        let inside = try FileManager.default.contentsOfDirectory(atPath: saved.path)
        #expect(inside.count == ConvertService.looseLimit + 1)
        #expect(inside.allSatisfy { $0.hasPrefix("many") && $0.hasSuffix(".jpg") })

        // A second batch doesn't merge into the first.
        let again = try await convert(ConvertService.looseLimit + 1, prefix: "again")
        #expect(again.made.first?.lastPathComponent == "Converted to JPEG 2")
        #expect(again.batch)
        #expect(!few.batch)
    }

    @Test func imagesAndPDFsBecomeOnePDF() async throws {
        let first = try makePNG("one.png")
        let second = try makePNG("two.png")
        let combined = folder.appendingPathComponent("both.pdf")
        try await Converters.combinedPDF([first, second], out: combined, stripLocation: true)
        #expect(PDFDocument(url: combined)?.pageCount == 2)
        let again = folder.appendingPathComponent("three.pdf")
        try await Converters.combinedPDF([combined, first], out: again, stripLocation: true)
        #expect(PDFDocument(url: again)?.pageCount == 3)
    }

    @Test func pdfPagesBecomeImages() async throws {
        let png = try makePNG("page.png")
        let pdf = folder.appendingPathComponent("doc.pdf")
        try await Converters.combinedPDF([png, png, png], out: pdf, stripLocation: true)
        let made = try await Converters.pdfPages(pdf, to: .png, folder: folder, base: "doc") { _ in }
        let pages = try FileManager.default.contentsOfDirectory(atPath: made.path).sorted()
        #expect(pages == ["doc 1.png", "doc 2.png", "doc 3.png"])

        let single = folder.appendingPathComponent("single.pdf")
        try await Converters.combinedPDF([png], out: single, stripLocation: true)
        let one = try await Converters.pdfPages(single, to: .jpeg, folder: folder, base: "single") { _ in }
        #expect(one.lastPathComponent == "single.jpg")
        // 842 pt on the long side, at twice the size.
        #expect(pixelSize(one) == CGSize(width: 1684, height: 1123))
    }

    /// A page whose media box is 600×800 with a 200×300 crop box at (100, 200): blue
    /// outside the crop, red inside, with a green band along the crop's top edge.
    private func croppedPage(rotation: Int) throws -> PDFPage {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 600, height: 800)
        let crop = CGRect(x: 100, y: 200, width: 200, height: 300)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(media)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(crop)
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: crop.minX, y: crop.maxY - 30, width: crop.width, height: 30))
        context.endPDFPage()
        context.closePDF()
        let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
        page.setBounds(crop, for: .cropBox)
        page.rotation = rotation
        return page
    }

    /// The colour at (x, y) from the image's top left, as "r", "g", "b" or "w".
    private func colour(_ image: CGImage, _ x: Int, _ y: Int) -> String {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        switch (pixel[0] > 128, pixel[1] > 128, pixel[2] > 128) {
        case (true, false, false): return "r"
        case (false, true, false): return "g"
        case (false, false, true): return "b"
        case (true, true, true): return "w"
        default: return "?"
        }
    }

    @Test func pdfPagesShowOnlyTheCropBox() throws {
        guard case .image(let image) = Converters.render(try croppedPage(rotation: 0), scale: 2) else {
            Issue.record("didn't render")
            return
        }
        // 200×300 points at twice the size.
        #expect((image.width, image.height) == (400, 600))
        // Nothing from outside the crop; the green band is at the top.
        #expect(colour(image, 2, 2) == "g")
        #expect(colour(image, 397, 2) == "g")
        #expect(colour(image, 2, 597) == "r")
        #expect(colour(image, 397, 597) == "r")
        #expect(colour(image, 200, 300) == "r")
    }

    @Test func aRotatedCroppedPageTurnsUpright() throws {
        guard case .image(let image) = Converters.render(try croppedPage(rotation: 90), scale: 2) else {
            Issue.record("didn't render")
            return
        }
        #expect((image.width, image.height) == (600, 400))
        // Turned a quarter clockwise: the top edge is now on the right.
        #expect(colour(image, 597, 2) == "g")
        #expect(colour(image, 597, 397) == "g")
        #expect(colour(image, 2, 2) == "r")
        #expect(colour(image, 2, 397) == "r")
        #expect(colour(image, 300, 200) == "r")
    }

    /// The bitmap's size is worked out before anything is allocated: too big at 2×
    /// renders smaller, too big even at 1× is refused.
    @Test func pageImagesStayWithinTheMemoryBudget() {
        let letter = Converters.pageImageSize(CGSize(width: 612, height: 792), rotation: 0, scale: 2)
        #expect(letter == .fits(.init(width: 1224, height: 1584, scale: 2)))
        let turned = Converters.pageImageSize(CGSize(width: 612, height: 792), rotation: 270, scale: 2)
        #expect(turned == .fits(.init(width: 1584, height: 1224, scale: 2)))

        // 8000×8000 points: 1 GB at 2×, so a lower scale that fits 400 MB.
        guard case .fits(let poster) = Converters.pageImageSize(CGSize(width: 8000, height: 8000), rotation: 0,
                                                                  scale: 2)
        else {
            Issue.record("a big page should still render")
            return
        }
        #expect(poster.scale < 2 && poster.scale >= 1)
        #expect((poster.width * 4 + 64) * poster.height <= Converters.pageBitmapBudget)
        #expect(poster.width > 9_000)

        // 14,400 points square (the largest a PDF page may be): 830 MB even at 1×.
        #expect(Converters.pageImageSize(CGSize(width: 14_400, height: 14_400), rotation: 0, scale: 2) == .tooLarge)
        #expect(Converters.pageImageSize(CGSize(width: 0, height: 800), rotation: 0, scale: 2) == .invalid)
        #expect(Converters.pageImageSize(CGSize(width: CGFloat.infinity, height: 800), rotation: 0, scale: 2)
                == .invalid)
        // A smaller budget, for the arithmetic.
        #expect(Converters.pageImageSize(CGSize(width: 100, height: 100), rotation: 0, scale: 2, budget: 30_000)
                == .tooLarge)
        guard case .fits(let small) = Converters.pageImageSize(CGSize(width: 100, height: 100), rotation: 0,
                                                                 scale: 2, budget: 100_000)
        else {
            Issue.record("should fit at a lower scale")
            return
        }
        #expect(small.scale < 2)
        #expect((small.width * 4 + 64) * small.height <= 100_000)
    }

    /// A few frames of H.264 and no sound track.
    private func makeSilentMovie(_ name: String) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let pool = try #require(adaptor.pixelBufferPool)
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            #expect(adaptor.append(try #require(buffer), withPresentationTime: CMTime(value: Int64(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    @Test func soundOnlyFromAVideoWithoutSoundSaysSo() async throws {
        let movie = try await makeSilentMovie("silent.mov")
        #expect(try await AVURLAsset(url: movie).loadTracks(withMediaType: .video).count == 1)
        await #expect(throws: ConvertError.noSound("silent.mov")) {
            try await Converters.convert(movie, to: .m4a, options: .init(), into: folder) { _ in }
        }
    }

    @Test func aPDFWithoutTextSaysSo() async throws {
        let pdf = folder.appendingPathComponent("picture.pdf")
        try await Converters.combinedPDF([try makePNG("p.png")], out: pdf, stripLocation: true)
        await #expect(throws: ConvertError.noText("picture.pdf")) {
            try await Converters.pdfText(pdf, out: folder.appendingPathComponent("picture.txt"))
        }
    }

    @Test @MainActor func documentsPrintToPDFAndWord() throws {
        let text = NSAttributedString(string: String(repeating: "A line of text.\n", count: 120))
        let pdf = folder.appendingPathComponent("text.pdf")
        try TextSystem.printPDF(text, to: pdf, name: "text")
        #expect((PDFDocument(url: pdf)?.pageCount ?? 0) >= 2)
        #expect(PDFDocument(url: pdf)?.string?.contains("A line of text.") == true)
        let docx = folder.appendingPathComponent("text.docx")
        try TextSystem.writeWord(text, to: docx, name: "text")
        let back = try NSAttributedString(url: docx, options: [:], documentAttributes: nil)
        #expect(back.string.contains("A line of text."))
    }

    @Test func markdownBecomesHTML() async throws {
        let md = folder.appendingPathComponent("notes.md")
        try "# Notes\n\n- a\n- b\n".write(to: md, atomically: true, encoding: .utf8)
        let out = folder.appendingPathComponent("notes.html")
        let note = try await Documents.convert(md, to: .html, useWord: false, out: out)
        #expect(note == nil)
        let html = try String(contentsOf: out, encoding: .utf8)
        #expect(html.contains("<title>notes</title>"))
        #expect(html.contains("<h1>Notes</h1>"))
    }

    @Test func audioBecomesWAV() async throws {
        // Half a second of silence as AIFF, written without any devices.
        let input = folder.appendingPathComponent("tone.aiff")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: input, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
            buffer.frameLength = 22_050
            try file.write(from: buffer)
        }
        let out = folder.appendingPathComponent("tone.wav")
        try await Converters.wav(input, out: out) { _ in }
        let result = try AVAudioFile(forReading: out)
        #expect(result.length == 22_050)
        #expect(result.fileFormat.channelCount == 2)
    }
}

/// Reading .xlsx files for CSV, without Excel.
struct XLSXTests {
    /// Zips the parts into an .xlsx with the system's `zip`.
    private func workbook(_ parts: [String: String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for (path, xml) in parts {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try xml.write(to: url, atomically: true, encoding: .utf8)
        }
        let out = folder.appendingPathExtension("xlsx")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = folder
        zip.arguments = ["-qr", out.path, "."]
        try zip.run()
        zip.waitUntilExit()
        try FileManager.default.removeItem(at: folder)
        return out
    }

    private let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private func sample() throws -> URL {
        try workbook([
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><workbookPr/><sheets>
                <sheet name="Sales" sheetId="1" r:id="rId1"/>
                <sheet name="Secret" sheetId="2" state="hidden" r:id="rId2"/>
                <sheet name="Q1/Q2" sheetId="3" r:id="rId3"/>
                </sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/>
                <Relationship Id="rId2" Type="\(rel)/worksheet" Target="worksheets/sheet2.xml"/>
                <Relationship Id="rId3" Type="\(rel)/worksheet" Target="/xl/worksheets/sheet3.xml"/>
                </Relationships>
                """,
            "xl/sharedStrings.xml": """
                <sst xmlns="\(main)"><si><t>名前</t></si><si><r><t>Hello, </t></r><r><t>"world"</t></r></si>
                <si><t>東京</t><rPh sb="0" eb="2"><t>トウキョウ</t></rPh></si></sst>
                """,
            "xl/styles.xml": """
                <styleSheet xmlns="\(main)"><numFmts><numFmt numFmtId="164" formatCode="yyyy/mm/dd;@"/>
                <numFmt numFmtId="165" formatCode="#,##0 &quot;days&quot;"/></numFmts>
                <cellStyleXfs><xf numFmtId="14"/></cellStyleXfs>
                <cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="22"/></cellXfs></styleSheet>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData>
                <row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>
                <row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" s="1"><v>46343</v></c><c r="C2" s="2"><v>12</v></c></row>
                <row r="4"><c r="A4" t="b"><v>1</v></c><c r="B4" s="3"><v>46343.5</v></c><c r="C4"><f>1/3</f><v>0.33333333333333331</v></c></row>
                <row r="5"><c r="A5" t="inlineStr"><is><t>line
                two</t></is></c><c r="B5" s="1"/></row>
                </sheetData></worksheet>
                """,
            "xl/worksheets/sheet2.xml": """
                <worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData></worksheet>
                """,
            "xl/worksheets/sheet3.xml": """
                <x:worksheet xmlns:x="\(main)"><x:sheetData><x:row><x:c><x:v>7</x:v></x:c><x:c t="str"><x:v>ok</x:v></x:c></x:row></x:sheetData></x:worksheet>
                """,
        ])
    }

    @Test func readsVisibleSheetsAsText() throws {
        let url = try sample()
        defer { try? FileManager.default.removeItem(at: url) }
        let sheets = try XLSX.read(url, name: "Book.xlsx")
        #expect(sheets.map(\.name) == ["Sales", "Q1/Q2"])
        #expect(sheets[0].rows == [
            ["名前", "", "Hello, \"world\""],
            ["東京", "2026-11-17", "12"],
            [],
            ["TRUE", "2026-11-17 12:00:00", "0.333333333333333"],
            ["line\ntwo"],
        ])
        #expect(sheets[1].rows == [["7", "ok"]])
    }

    @Test func writesOneCSVOrAFolderOfThem() async throws {
        let url = try sample()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        let made = try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book")
        #expect(made.lastPathComponent == "Book")
        let names = try FileManager.default.contentsOfDirectory(atPath: made.path).sorted()
        #expect(names == ["Q1-Q2.csv", "Sales.csv"])
        let data = try Data(contentsOf: made.appendingPathComponent("Sales.csv"))
        #expect(data.starts(with: [0xEF, 0xBB, 0xBF]))
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        #expect(text.hasPrefix("名前,,\"Hello, \"\"world\"\"\"\r\n東京,2026-11-17,12\r\n,,\r\n"))
    }

    /// A colour in a number format doesn't make it a duration, and a conditional
    /// format's numFmt doesn't replace the workbook's own with the same id.
    @Test func coloursAndConditionalFormatsStayNumbers() async throws {
        let url = try workbook([
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
                """,
            "xl/styles.xml": """
                <styleSheet xmlns="\(main)"><numFmts>
                <numFmt numFmtId="164" formatCode="[Magenta]0.00"/><numFmt numFmtId="165" formatCode="[mm]:ss"/>
                <numFmt numFmtId="166" formatCode="0.0"/></numFmts>
                <cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="166"/></cellXfs>
                <dxfs><dxf><numFmt numFmtId="166" formatCode="[h]:mm"/></dxf></dxfs></styleSheet>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData>
                <row r="1"><c r="A1" s="1"><v>12.5</v></c><c r="B1" s="2"><v>0.0625</v></c><c r="C1" s="3"><v>2.5</v></c></row>
                </sheetData></worksheet>
                """,
        ])
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        let styles = try #require(XLSX.numberStyles(Data("""
            <styleSheet><numFmts><numFmt numFmtId="164" formatCode="[Magenta]0.00"/>
            <numFmt numFmtId="165" formatCode="[mm]:ss"/><numFmt numFmtId="166" formatCode="0.0"/></numFmts>
            <cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="166"/></cellXfs>
            <dxfs><dxf><numFmt numFmtId="166" formatCode="[h]:mm"/></dxf></dxfs></styleSheet>
            """.utf8)))
        #expect(styles == [2: .elapsed])
        let made = try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book")
        let text = String(decoding: try Data(contentsOf: made).dropFirst(3), as: UTF8.self)
        // 0.0625 days is 1.5 hours.
        #expect(text == "12.5,1:30:00,2.5\r\n")
    }

    @Test func hostileFilesDontCrashOrBalloon() throws {
        let url = try workbook([
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData>
                <row r="-9223372036854775808"><c><v>1</v></c></row>
                <row r="9223372036854775807"/><row/><row/>
                <row r="1"><c r="XFD1"><v>1</v></c></row><row r="1048576"><c r="A1048576"><v>1</v></c></row>
                </sheetData></worksheet>
                """,
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ConvertError.tooLarge("Big.xlsx")) { try XLSX.read(url, name: "Big.xlsx") }
    }

    /// Two visible sheets and a chart sheet; `second` is the second sheet's XML, or nil
    /// to leave its part out.
    private func twoSheets(second: String?) throws -> URL {
        var parts = [
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets>
                <sheet name="One" sheetId="1" r:id="rId1"/><sheet name="Chart" sheetId="2" r:id="rId2"/>
                <sheet name="Two" sheetId="3" r:id="rId3"/></sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/>
                <Relationship Id="rId2" Type="\(rel)/chartsheet" Target="chartsheets/sheet1.xml"/>
                <Relationship Id="rId3" Type="\(rel)/worksheet" Target="worksheets/sheet2.xml"/></Relationships>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData></worksheet>
                """,
        ]
        if let second { parts["xl/worksheets/sheet2.xml"] = second }
        return try workbook(parts)
    }

    @Test func chartSheetsAreLeftOutOnPurpose() throws {
        let url = try twoSheets(second: """
            <worksheet xmlns="\(main)"><sheetData><row r="1"><c r="A1"><v>2</v></c></row></sheetData></worksheet>
            """)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try XLSX.read(url, name: "Book.xlsx").map(\.name) == ["One", "Two"])
    }

    @Test(arguments: [
        nil,
        // Cut off part-way: the first cell parses, then the XML breaks.
        "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData><row r=\"1\"><c r=\"A1\"><v>2</v></c></row><row r=\"2\"><c r=\"A2\"><v>3",
    ])
    func aMissingOrBrokenSheetFailsWithNothingSaved(second: String?) async throws {
        let url = try twoSheets(second: second)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        #expect(throws: ConvertError.unreadable("Book.xlsx")) { try XLSX.read(url, name: "Book.xlsx") }
        await #expect(throws: ConvertError.unreadable("Book.xlsx")) {
            try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    /// One visible sheet holding `cells` (a row's XML), with `extra` parts added or,
    /// as "", left out.
    private func oneSheet(_ cells: String, _ extra: [String: String] = [:]) throws -> URL {
        var parts = [
            "xl/workbook.xml": """
                <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>
                """,
            "xl/_rels/workbook.xml.rels": """
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
                """,
            "xl/worksheets/sheet1.xml": """
                <worksheet xmlns="\(main)"><sheetData><row r="1">\(cells)</row></sheetData></worksheet>
                """,
        ]
        for (path, xml) in extra { parts[path] = xml.isEmpty ? nil : xml }
        return try workbook(parts)
    }

    /// Fails as unreadable, and saves nothing.
    private func expectUnreadable(_ url: URL) async throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: out)
        }
        #expect(throws: ConvertError.unreadable("Book.xlsx")) { try XLSX.read(url, name: "Book.xlsx") }
        await #expect(throws: ConvertError.unreadable("Book.xlsx")) {
            try await XLSX.csv(url, name: "Book.xlsx", folder: out, base: "Book")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test func inlineTextNeedsNoSharedStrings() throws {
        let url = try oneSheet(#"<c r="A1" t="inlineStr"><is><t>hi</t></is></c><c r="B1"><v>2</v></c><c r="C1" t="s"/>"#)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try XLSX.read(url, name: "Book.xlsx") == [XLSX.Sheet(name: "S", rows: [["hi", "2"]])])
    }

    @Test func aSharedStringThatIsntThereFails() async throws {
        // No table at all.
        try await expectUnreadable(try oneSheet(#"<c r="A1" t="s"><v>0</v></c>"#))
        // Past the end of the table, or not a number.
        let table = ["xl/sharedStrings.xml": #"<sst xmlns="\#(main)"><si><t>only</t></si></sst>"#]
        try await expectUnreadable(try oneSheet(#"<c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>"#, table))
        try await expectUnreadable(try oneSheet(#"<c r="A1" t="s"><v>x</v></c>"#, table))
        // In range: fine.
        let fine = try oneSheet(#"<c r="A1" t="s"><v>0</v></c>"#, table)
        defer { try? FileManager.default.removeItem(at: fine) }
        #expect(try XLSX.read(fine, name: "Book.xlsx").first?.rows == [["only"]])
    }

    @Test(arguments: ["xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/styles.xml"])
    func cutOffWorkbookPartsFail(path: String) async throws {
        let whole = [
            "xl/workbook.xml": #"<workbook xmlns="\#(main)" xmlns:r="\#(rel)"><sheets><sheet name="S" sheetId="1" r:id="rId1"/><sheet name="T" sheetId="2" r:id="rId2"/></sheets></workbook>"#,
            "xl/_rels/workbook.xml.rels": #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="\#(rel)/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="\#(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>"#,
            "xl/styles.xml": #"<styleSheet xmlns="\#(main)"><cellXfs><xf numFmtId="0"/><xf numFmtId="14"/></cellXfs></styleSheet>"#,
        ]
        // Whole, it reads; cut off after the first sheet, relationship or style, it fails.
        let good = try oneSheet(#"<c r="A1" s="1"><v>46343</v></c>"#, whole)
        #expect(try XLSX.read(good, name: "Book.xlsx").first?.rows == [["2026-11-17"]])
        try? FileManager.default.removeItem(at: good)
        let text = try #require(whole[path])
        let cut = String(text[..<text.range(of: "/>")!.upperBound])
        try await expectUnreadable(try oneSheet(#"<c r="A1" s="1"><v>46343</v></c>"#, [path: cut].merging(whole) { a, _ in a }))
    }

    @Test func brokenSharedStringsFail() {
        #expect(throws: ConvertError.unreadable("B.xlsx")) {
            try XLSX.sharedStrings(Data("<sst><si><t>a</t></si><si><t>b".utf8), limit: 10, name: "B.xlsx")
        }
    }

    @Test func quotesEveryKindOfLineBreak() {
        let fields = ["a\r\nb", "\r\n", "a\rb", "a\nb", "plain", "x,y"]
        for value in fields where value != "plain" {
            #expect(XLSX.field(value).hasPrefix("\""), "\(value.debugDescription)")
        }
        #expect(XLSX.field("plain") == "plain")
        // Read back by a reader that goes scalar by scalar: one record, the same fields.
        let rows = IWorkAutomation.csvRows(XLSX.csv([fields]))
        #expect(rows == [fields])
    }

    @Test func notAWorkbook() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).xlsx")
        try Data("not a zip".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ConvertError.unreadable("Fake.xlsx")) { try XLSX.read(url, name: "Fake.xlsx") }
    }

    @Test func cellsAndDates() {
        #expect(XLSX.column("A1") == 0)
        #expect(XLSX.column("AB12") == 27)
        #expect(XLSX.column("XFD1") == 16_383)
        #expect(XLSX.column("12") == nil)
        #expect(XLSX.date(1, date1904: false) == "1900-01-01")
        #expect(XLSX.date(61, date1904: false) == "1900-03-01")
        #expect(XLSX.date(1, date1904: true) == "1904-01-02")
        #expect(XLSX.date(0.75, date1904: false) == "18:00:00")
        #expect(XLSX.date(-1, date1904: false) == nil)
        #expect(XLSX.numberStyle(id: 14, code: nil) == .date)
        #expect(XLSX.numberStyle(id: 170, code: "[$-409]mmm d, yyyy") == .date)
        #expect(XLSX.numberStyle(id: 171, code: "#,##0.00 \"days\"") == nil)
        #expect(XLSX.numberStyle(id: 172, code: "[Red]0.0") == nil)
        #expect(XLSX.numberStyle(id: 173, code: "0.0 _s") == nil)
        #expect(XLSX.numberStyle(id: 174, code: "h:mm AM/PM") == .time)
        #expect(XLSX.numberStyle(id: 175, code: "[h]:mm") == .elapsed)
        #expect(XLSX.numberStyle(id: 176, code: "[mm]:ss") == .elapsed)
        #expect(XLSX.numberStyle(id: 177, code: "[SS]") == .elapsed)
        #expect(XLSX.numberStyle(id: 178, code: "[Magenta]0.00") == nil)
        #expect(XLSX.numberStyle(id: 179, code: "[Black]#,##0;[Red]-#,##0") == nil)
        #expect(XLSX.numberStyle(id: 180, code: "[Red][h]:mm") == .elapsed)
        #expect(XLSX.numberStyle(id: 0, code: nil) == nil)
        #expect(XLSX.dateTime(1.25, style: .elapsed, date1904: false) == "30:00:00")
        #expect(XLSX.dateTime(46343.75, style: .time, date1904: false) == "18:00:00")
        #expect(XLSX.format(1e15) == "1000000000000000")
        #expect(XLSX.format(0.1 + 0.2) == "0.3")
        #expect(XLSX.unescape("a_x000D_b_x005F_x") == "a\rb_x")
        #expect(XLSX.resolve("../xl/worksheets/sheet1.xml") == "xl/worksheets/sheet1.xml")
        #expect(XLSX.resolve("/xl/a.xml") == "xl/a.xml")
        #expect(XLSX.cell("B12")! == (1, 11))
        #expect(XLSX.cell("A0")?.row == nil)
        #expect(XLSX.csv([["a", "b c", " x"], ["1"]]) == "a,b c,\" x\"\r\n1,,\r\n")
        #expect(XLSX.fileName(".hidden/one:two") == "_hidden-one-two")
    }
}

/// The AppleScript sent to Keynote, Numbers and Pages, as text: nothing is run.
struct IWorkScriptTests {
    /// One-word terms of the three apps' dictionaries (from `sdef`) that read like
    /// variable names. A variable with one of these names silently means the app's
    /// property instead.
    private let terms: Set<String> = [
        "address", "alignment", "author", "automatic", "borders", "bottom", "cell", "center", "character",
        "chart", "color", "column", "cover", "data", "date", "description", "direction", "duration", "export",
        "file", "files", "filtered", "font", "format", "formula", "frozen", "genre", "group", "height", "hint",
        "id", "image", "language", "left", "line", "locked", "name", "number", "page", "paragraph", "parent",
        "password", "position", "presentation", "range", "rating", "right", "row", "scale", "section",
        "selection", "shape", "sheet", "size", "skipped", "slide", "spreadsheet", "start", "table", "tag",
        "template", "text", "theme", "title", "top", "type", "value", "width", "word", "saved", "document",
        "documents", "window", "result", "version", "modified",
    ]

    private func variables(in script: String) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: #"\bset (\w+) to\b|\brepeat with (\w+) in\b|\bon \w+\(([^)]*)\)"#)
        var names: Set<String> = []
        for match in pattern.matches(in: script, range: NSRange(script.startIndex..., in: script)) {
            for group in 1...3 {
                guard let range = Range(match.range(at: group), in: script) else { continue }
                for name in script[range].split(separator: ",") {
                    names.insert(name.trimmingCharacters(in: .whitespaces))
                }
            }
        }
        return names
    }

    @Test(arguments: [ConvertApp.keynote, .numbers, .pages])
    func variablesAreNotDictionaryTerms(app: ConvertApp) {
        let scripts = [IWorkAutomation.script(for: app, bundleID: app.bundleIDs[0]),
                       IWorkAutomation.readyScript(bundleID: app.bundleIDs[0], launching: true),
                       IWorkAutomation.readyScript(bundleID: app.bundleIDs[0], launching: false)]
        for script in scripts {
            let names = variables(in: script)
            #expect(!names.isEmpty)
            #expect(names.isDisjoint(with: terms), "\(names.intersection(terms))")
        }
    }

    @Test func eachAppExportsItsOwnFormats() {
        let keynote = IWorkAutomation.script(for: .keynote, bundleID: "com.apple.Keynote")
        #expect(keynote.contains(#"tell application id "com.apple.Keynote""#))
        #expect(keynote.contains(#"if exportKind is "pdf" then"#))
        #expect(keynote.contains("export theDoc to outFile as PDF with properties {PDF image quality:Best}"))
        #expect(keynote.contains(#"else if exportKind is "powerPoint" then"#))
        #expect(keynote.contains("export theDoc to outFile as Microsoft PowerPoint"))
        #expect(!keynote.contains("Microsoft Excel"))

        let numbers = IWorkAutomation.script(for: .numbers, bundleID: "com.apple.iWork.Numbers")
        #expect(numbers.contains(#"tell application id "com.apple.iWork.Numbers""#))
        #expect(numbers.contains("as Microsoft Excel with properties {exclude summary worksheet:true}"))
        #expect(numbers.contains("as PDF with properties {image quality:Best}"))

        let pages = IWorkAutomation.script(for: .pages, bundleID: "com.apple.Pages")
        #expect(pages.contains("as Microsoft Word"))
        #expect(pages.contains(#"else if exportKind is "text" then"#))
        #expect(pages.contains("as unformatted text"))
        // An unknown format is an error, not a silent success.
        #expect(pages.contains(#"error "unknown format""#))
        #expect(IWorkAutomation.exports(for: .word).isEmpty)
    }

    @Test func closesOnlyWhatItOpenedAndNeverSaves() {
        let script = IWorkAutomation.script(for: .pages, bundleID: "com.apple.Pages")
        // New since the app was asked, and in the job's folder or imported under the
        // copy's name.
        #expect(script.contains("if knownIds does not contain docId then"))
        #expect(script.contains(#"docPath contains jobId or (docPath is "" and (docName is importName or docName is copyName))"#))
        #expect(script.contains("saving no"))
        #expect(!script.contains("save theDoc"))
        #expect(script.contains(#"if quitting is "quit" and (count of documents) is 0 then quit"#))
        // macOS refusing to let the notch control the app is told apart.
        #expect(script.contains("-1743"))
        #expect(IWorkAutomation.readyScript(bundleID: "com.apple.Pages", launching: true)
            .contains(#"if errorNumber is -1743 then return "denied""#))
        // The tidy handler takes the arguments the conversion passes after the format.
        #expect(IWorkAutomation.tidyHandler(bundleID: "com.apple.Pages")
            .contains("on tidy(jobId, knownIds, importName, copyName, quitting)"))
    }

    /// The handlers of `script` ("run", "tidy", …) and their text.
    private func handlers(in script: String) -> [(name: String, body: String)] {
        var found: [(String, String)] = []
        var current: (name: String, lines: [String])?
        for line in script.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if current == nil, trimmed.hasPrefix("on ") {
                let name = trimmed.dropFirst(3).prefix { $0 != "(" && $0 != " " }
                current = (String(name), [])
            } else if let open = current, trimmed == "end \(open.name)" {
                found.append((open.name, open.lines.joined(separator: "\n")))
                current = nil
            } else {
                current?.lines.append(trimmed)
            }
        }
        return found
    }

    /// Scripts that can run after a stop, or after the app this conversion launched
    /// has quit, never start it again: each handler that talks to the app first checks
    /// that it's running, and none launches it. (`ourDocs` is only called from those.)
    @Test(arguments: [ConvertApp.keynote, .numbers, .pages])
    func laterScriptsNeverLaunchTheApp(app: ConvertApp) {
        let id = app.bundleIDs[0]
        let guardLine = #"if not (application id "\#(id)" is running) then return"#
        let scripts = [IWorkAutomation.tidyHandler(bundleID: id),
                       IWorkAutomation.script(for: app, bundleID: id),
                       IWorkAutomation.readyScript(bundleID: id, launching: false)]
        for script in scripts {
            #expect(!script.contains("to launch"))
            let talking = handlers(in: script).filter { $0.name != "ourDocs" && $0.body.contains("application id") }
            #expect(!talking.isEmpty)
            for handler in talking {
                let check = handler.body.range(of: guardLine)
                let tell = handler.body.range(of: #"tell application id "\#(id)""#)
                #expect(check != nil, "\(handler.name) has no is-running check")
                if let check, let tell { #expect(check.lowerBound < tell.lowerBound, "\(handler.name)") }
            }
        }
        // The tidy run after a stop goes through the guarded handler only.
        #expect(IWorkAutomation.tidyHandler(bundleID: id).contains(guardLine + "\n"))
        // The ready script checks again on every try, not just at the start.
        let waiting = IWorkAutomation.readyScript(bundleID: id, launching: false)
        #expect(waiting.components(separatedBy: guardLine).count - 1 == 2)
        // Only a conversion that didn't launch the app itself asks the script to.
        #expect(IWorkAutomation.readyScript(bundleID: id, launching: true)
            .contains(#"tell application id "\#(id)" to launch"#))
    }

    @Test func readsCSVAsNumbersWritesIt() {
        #expect(IWorkAutomation.csvRows("a,b\r\n\"x, \"\"y\"\"\",2\r\n") == [["a", "b"], ["x, \"y\"", "2"]])
        #expect(IWorkAutomation.csvRows("\"line\nbreak\",z\n,") == [["line\nbreak", "z"], ["", ""]])
        #expect(IWorkAutomation.csvRows("") == [])
    }

    @Test func tidiesNumbersCSV() {
        // Numbers pads rows to the table's width and keeps its empty rows.
        let padded = "Item,Cost,,,\r\nCafé,12.5,,,\r\n\"北京, \"\"trip\"\"\",300,,,\r\n,,,,\r\n"
        let tidied = IWorkAutomation.tidiedCSV(Data(padded.utf8))
        #expect(tidied.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(String(decoding: tidied.dropFirst(3), as: UTF8.self)
            == "Item,Cost\r\nCafé,12.5\r\n\"北京, \"\"trip\"\"\",300\r\n")
        // A byte-order mark already there isn't doubled.
        let marked = IWorkAutomation.tidiedCSV(Data([0xEF, 0xBB, 0xBF]) + Data("a,b\n".utf8))
        #expect(String(decoding: marked.dropFirst(3), as: UTF8.self) == "a,b\r\n")
    }

    @Test func textGetsLineFeeds() {
        let data = IWorkAutomation.normalizedText(Data("Café\r北京\r\nend".utf8))
        #expect(String(decoding: data, as: UTF8.self) == "Café\n北京\nend\n")
    }
}

/// Excel's clean-up, as text: nothing is run (tests never send Apple events).
struct ExcelScriptTests {
    @Test func closesOnlyItsOwnWorkbooksAndNeverDiscardsOthers() {
        let script = ExcelAutomation.tidyHandler
        // Its own: the conversion's id is in the path of its copy and of what it saved.
        #expect(script.contains("if (item i of paths as text) contains theId then close workbook i saving no"))
        #expect(script.components(separatedBy: "close workbook").count == 2)
        // Started by the conversion ("quit") and nothing left open, not even a Personal
        // Macro Workbook or a book named "PERSONAL…": an already-running Excel is
        // passed "stay" and never quits.
        #expect(script.contains(#"if quitting is "quit" and (count of workbooks) is 0 then quit"#))
        #expect(!script.contains("PERSONAL"))
        // Nothing application-wide is thrown away.
        #expect(!script.contains("quit saving no"))
    }
}

/// The AppleScript sent to Microsoft Word, as text: nothing is run.
struct WordScriptTests {
    @Test func findsTheCopyByNameAndAlwaysClosesIt() {
        let script = WordAutomation.script
        // Word's `open` returns nothing: a variable set to it is undefined.
        #expect(!script.contains("to open inFile"))
        #expect(script.contains("open inFile read only true"))
        #expect(script.contains("if (item i of docNames as text) contains theId then"))
        // Closed whether or not the save worked, then the error is passed on.
        #expect(script.contains("my tidy(theId, item 5 of argv)"))
        #expect(script.contains("close document i saving no"))
        #expect(script.contains("error failure"))
    }

    @Test func variablesAreNotWordTerms() {
        // Terms of Word's dictionary (from `sdef`) that read like variable names.
        let terms: Set<String> = ["saved", "path", "name", "document", "text", "id", "file", "content", "range",
                                  "result", "selection", "paragraph", "page", "section", "window", "format"]
        let pattern = try! NSRegularExpression(pattern: #"\bset (\w+) to\b|\bon \w+\(([^)]*)\)"#)
        let script = WordAutomation.script
        var names: Set<String> = []
        for match in pattern.matches(in: script, range: NSRange(script.startIndex..., in: script)) {
            for group in 1...2 {
                guard let range = Range(match.range(at: group), in: script) else { continue }
                script[range].split(separator: ",").forEach { names.insert($0.trimmingCharacters(in: .whitespaces)) }
            }
        }
        #expect(names.contains("theDoc"))
        #expect(names.isDisjoint(with: terms), "\(names.intersection(terms))")
    }
}

/// A 60×40 PNG at `url`.
private func writePNG(_ url: URL) throws {
    let context = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(destination))
}

/// Which saved files Stop and Undo may move to the Bin.
struct SavedOutputTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SavedOutput-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private func write(_ name: String, _ text: String = "x") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aFileSavedOverItStays() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try write("out.jpg")
        let record = try #require(SavedOutput.record(url))
        #expect(record.removable() == [url])
        // Another file under the same name, as an app saving over it makes.
        try FileManager.default.removeItem(at: url)
        _ = try write("out.jpg", "mine")
        #expect(record.removable().isEmpty)
        // Gone: nothing to do.
        try FileManager.default.removeItem(at: url)
        #expect(record.removable().isEmpty)
    }

    @Test func aFolderGivesUpOnlyWhatItMade() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let batch = folder.appendingPathComponent("Converted to JPEG")
        let first = try write("Converted to JPEG/a.jpg")
        let second = try write("Converted to JPEG/sheets/b.csv")
        let record = try #require(SavedOutput.record(batch))
        // Untouched (Finder's view settings don't count): the whole folder.
        _ = try write("Converted to JPEG/.DS_Store")
        #expect(record.removable() == [batch])

        // Something of the user's put in it: only what was made, never the folder.
        _ = try write("Converted to JPEG/notes.txt", "mine")
        #expect(Set(record.removable()) == [first, batch.appendingPathComponent("sheets")])
        // And one of the files replaced as well.
        try FileManager.default.removeItem(at: first)
        _ = try write("Converted to JPEG/a.jpg", "mine")
        #expect(record.removable() == [batch.appendingPathComponent("sheets")])
        _ = try write("Converted to JPEG/sheets/c.csv", "mine")
        #expect(record.removable() == [second])
    }

    /// A folder that can't be listed (its permissions changed, say): what's in it is
    /// unknown, so it and everything in it stay.
    @Test func aFolderThatCantBeListedStays() throws {
        let batch = folder.appendingPathComponent("Converted to JPEG")
        let sheets = batch.appendingPathComponent("sheets")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: batch.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sheets.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let first = try write("Converted to JPEG/a.jpg")
        _ = try write("Converted to JPEG/sheets/b.csv")
        let record = try #require(SavedOutput.record(batch))
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: batch.path)
        #expect(record.removable().isEmpty)

        // Only the inner folder: the rest can still go, never that folder.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: batch.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: sheets.path)
        #expect(record.removable() == [first])
        // Unlistable when it was saved: not claimed at all.
        let later = try #require(SavedOutput.record(batch))
        #expect(later.contents?["sheets"] == nil)
        #expect(later.removable() == [first])
    }

    @Test func stopLeavesAFileReplacedDuringTheBatch() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let inputs = try (1...3).map { index in
            let url = folder.appendingPathComponent("in\(index).png")
            try writePNG(url)
            return url
        }
        let outcome = await Task {
            await ConvertService.run(inputs, to: .jpeg, combining: false, options: .init(),
                                     destination: .folder, folder: out.path) { done, fraction in
                // After the first lands: someone saves over it, then Stop is pressed.
                guard done == 1, fraction == 0 else { return }
                let landed = out.appendingPathComponent("in1.jpg")
                try? FileManager.default.removeItem(at: landed)
                try? Data("mine".utf8).write(to: landed)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }.value
        #expect(outcome.cancelled)
        #expect(outcome.saved.map(\.url.lastPathComponent) == ["in1.jpg"])
        #expect(outcome.saved.flatMap { $0.removable() }.isEmpty)
    }
}

/// What the finished panel says under the result.
struct ConvertSummaryTests {
    @Test func everyMaterialLineIsKeptMostImportantFirst() {
        var outcome = ConvertService.Outcome()
        outcome.converted = 2
        outcome.failures = [.failed("c.mov"), .tooLarge("d.mov")]
        outcome.warnings = ["a.mkv – No sound: its DTS audio can't be converted."]
        outcome.notes = ["Your chosen folder couldn't be saved to."]
        #expect(ConvertService.summary(of: outcome) == [
            "Converted 2 of 4. Couldn't convert c.mov.",
            "d.mov is too large to convert here.",
            "a.mkv – No sound: its DTS audio can't be converted.",
            "Your chosen folder couldn't be saved to.",
        ])
        #expect(ConvertService.summary(of: .init()).isEmpty)
    }

    @Test func saysWhereResultsActuallyWent() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
        let downloads = url("/Users/me/Downloads")
        func said(_ results: [String], _ sources: [String]) -> String {
            ConvertService.savedDescription(of: results.map(url), from: sources.map(url), downloads: downloads)
        }
        #expect(said(["/Users/me/Downloads/a.jpg"], ["/Users/me/Desktop/a.png"]) == "to Downloads")
        #expect(said(["/Users/me/Desktop/a.jpg"], ["/Users/me/Desktop/a.png"]) == "next to the original")
        #expect(said(["/Users/me/Exports/a.jpg"], ["/Users/me/Desktop/a.png"]) == "to Exports")
        // A batch beside originals in two folders, and one that partly fell back.
        #expect(said(["/A/a.jpg", "/B/b.jpg"], ["/A/a.png", "/B/b.png"]) == "next to the originals")
        #expect(said(["/A/a.jpg", "/Users/me/Downloads/b.jpg"], ["/A/a.png", "/B/b.png"]) == "to 2 folders")
        // A big batch: the folder holding them.
        #expect(said(["/Users/me/Downloads/Converted to JPEG"], ["/A/a.png", "/A/b.png"]) == "to Downloads")
    }
}

/// The service as the panel drives it, with a fake Bin. Converts PNGs to JPEG into a
/// temporary folder (the settings are put back afterwards).
@MainActor
@Suite(.serialized)
final class ConvertServiceTests {
    private let folder: URL
    private let out: URL
    private let settings = AppSettings.shared
    private let before: (SaveLocation, String, Bool)
    private var binned: [[URL]] = []
    private var binFails = false
    /// The fake Bin takes its time while this is set.
    private var binPaused = false
    private var relaunches = 0

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ConvertService-\(UUID().uuidString)")
        out = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        before = (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled)
        settings.convertSaveLocation = .folder
        settings.convertFolder = out.path
        settings.convertDropEnabled = true
    }

    /// Every test ends with this.
    private func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
        (settings.convertSaveLocation, settings.convertFolder, settings.convertDropEnabled) = before
    }

    /// Sizes come from `sizer` when given.
    private func service(sizer: ConvertService.Sizer? = nil) -> ConvertService {
        let recycle: ConvertService.Recycler = { [unowned self] urls in
            binned.append(urls)
            while binPaused { try await Task.sleep(for: .milliseconds(5)) }
            if binFails { throw CocoaError(.fileWriteNoPermission) }
        }
        if let sizer { return ConvertService(settings: settings, recycle: recycle, sizer: sizer) }
        return ConvertService(settings: settings, recycle: recycle)
    }

    /// Takes a while for files named "slow…", saying 111 bytes; 222 for others.
    private let slowSizer: ConvertService.Sizer = { urls in
        if urls.contains(where: { $0.lastPathComponent.hasPrefix("slow") }) {
            try? await Task.sleep(for: .milliseconds(200))
            return 111
        }
        return 222
    }

    @Test func anOldSizeNeverReachesANewerDrop() async throws {
        defer { cleanUp() }
        let slow = folder.appendingPathComponent("slow.png")
        let fast = folder.appendingPathComponent("fast.png")
        try writePNG(slow)
        try writePNG(fast)
        let convert = service(sizer: slowSizer)
        convert.stage([slow])
        #expect(convert.phase == .choosing)
        #expect(convert.filesSize == nil)
        convert.stage([fast])
        try await Task.sleep(for: .milliseconds(500))
        #expect(convert.filesSize == 222)
    }

    @Test func theDropCanBeDismissedWhileItsSizeIsWorkedOut() async throws {
        defer { cleanUp() }
        let slow = folder.appendingPathComponent("slow.png")
        try writePNG(slow)
        let convert = service(sizer: slowSizer)
        convert.stage([slow])
        convert.dismiss()
        #expect(convert.phase == .idle)
        try await Task.sleep(for: .milliseconds(500))
        #expect(convert.filesSize == nil)
    }

    @Test func sizesAddUpFoldersInOnePass() async throws {
        defer { cleanUp() }
        let package = folder.appendingPathComponent("Deck.key", isDirectory: true)
        try FileManager.default.createDirectory(at: package.appendingPathComponent("Data"), withIntermediateDirectories: true)
        try Data(count: 1000).write(to: package.appendingPathComponent("Index.zip"))
        try Data(count: 500).write(to: package.appendingPathComponent("Data/a.png"))
        let file = folder.appendingPathComponent("b.txt")
        try Data(count: 24).write(to: file)
        #expect(await ConvertService.measure([package, file]) == 1524)
    }

    private func pngs(_ count: Int) throws -> [URL] {
        try (1...count).map { index in
            let url = folder.appendingPathComponent("in\(index).png")
            try writePNG(url)
            return url
        }
    }

    private func converted(_ count: Int) async throws -> ConvertService {
        let convert = service()
        convert.stage(try pngs(count))
        convert.convert(to: .jpeg)
        await convert.job?.value
        #expect(convert.phase == .finished)
        return convert
    }

    private func waitForBin() async throws {
        for _ in 0..<200 where binned.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func undoBinsWhatItMadeButNotWhatReplacedIt() async throws {
        defer { cleanUp() }
        let convert = try await converted(2)
        let results = convert.results
        #expect(results.count == 2)
        try FileManager.default.removeItem(at: results[0])
        try Data("mine".utf8).write(to: results[0])
        convert.undo()
        try await waitForBin()
        #expect(binned == [[results[1]]])
        #expect(convert.phase == .choosing)
    }

    @Test func undoLeavesWhatWasPutInTheBatchFolder() async throws {
        defer { cleanUp() }
        let convert = try await converted(ConvertService.looseLimit + 1)
        let batch = try #require(convert.results.first)
        try Data("mine".utf8).write(to: batch.appendingPathComponent("notes.txt"))
        convert.undo()
        try await waitForBin()
        let names = try #require(binned.first).map(\.lastPathComponent)
        #expect(names.count == ConvertService.looseLimit + 1)
        #expect(names.allSatisfy { $0.hasSuffix(".jpg") })
    }

    @Test func aFailureOutOfSightWaitsThroughSleep() async throws {
        defer { cleanUp() }
        let broken = folder.appendingPathComponent("broken.png")
        try Data("not a picture".utf8).write(to: broken)
        let convert = service()
        convert.panelOpened()
        convert.stage([broken])
        let targets = convert.targets
        convert.convert(to: .jpeg)
        convert.panelClosed()
        await convert.job?.value
        guard case .failed = convert.phase else {
            Issue.record("expected a failure, got \(convert.phase)")
            return
        }
        #expect(convert.unseen)
        // The Mac sleeps: the panel is closed again.
        convert.panelClosed()
        #expect(convert.phase.isFailed)
        #expect(convert.targets == targets && convert.files == [broken])
        // Shown, then closed: gone.
        convert.panelOpened()
        #expect(!convert.unseen)
        #expect(convert.phase.isFailed)
        convert.panelClosed()
        #expect(convert.phase == .idle)
    }

    @Test func theLabelFollowsTheFilesNotASettingChangedMidway() async throws {
        defer { cleanUp() }
        let convert = service()
        convert.stage(try pngs(2))
        convert.convert(to: .jpeg)
        // Changed while it converts: this job still saves where it started to.
        settings.convertSaveLocation = .downloads
        await convert.job?.value
        #expect(convert.results.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == out.standardizedFileURL })
        #expect(convert.savedDescription == "to out")
    }

    /// Holds the measuring of what a conversion made until let go, so Stop can be
    /// pressed then.
    private actor Gate {
        private(set) var reached = false
        private(set) var isOpen = false
        func arrive() { reached = true }
        func open() { isOpen = true }
    }

    /// A sizer that waits at `gate` for anything in the output folder.
    private func gated(_ gate: Gate) -> ConvertService.Sizer {
        let out = out.standardizedFileURL
        return { urls in
            guard urls.contains(where: { $0.deletingLastPathComponent().standardizedFileURL == out }) else { return 1 }
            await gate.arrive()
            while !(await gate.isOpen) { await Task.yield() }
            return 1
        }
    }

    @Test func stopWhileTheResultsAreMeasuredStillStops() async throws {
        defer { cleanUp() }
        let gate = Gate()
        let convert = service(sizer: gated(gate))
        convert.panelOpened()
        convert.stage(try pngs(2))
        convert.convert(to: .jpeg)
        while !(await gate.reached) { try await Task.sleep(for: .milliseconds(5)) }
        let made = [out.appendingPathComponent("in1.jpg"), out.appendingPathComponent("in2.jpg")]
        // Meanwhile one was saved over: that one is the user's now.
        try FileManager.default.removeItem(at: made[0])
        try Data("mine".utf8).write(to: made[0])
        convert.stop()
        await gate.open()
        await convert.job?.value
        #expect(convert.phase == .choosing)
        #expect(convert.results.isEmpty)
        try await waitForBin()
        #expect(binned == [made[1]].map { [$0] })
        #expect(FileManager.default.fileExists(atPath: made[0].path))
    }

    @Test func stopWhileABatchFolderIsMeasuredBinsTheFolder() async throws {
        defer { cleanUp() }
        let gate = Gate()
        let convert = service(sizer: gated(gate))
        convert.panelOpened()
        convert.stage(try pngs(ConvertService.looseLimit + 1))
        convert.convert(to: .jpeg)
        while !(await gate.reached) { try await Task.sleep(for: .milliseconds(5)) }
        convert.stop()
        await gate.open()
        await convert.job?.value
        #expect(convert.phase == .choosing)
        try await waitForBin()
        let binnedNow = try #require(binned.first)
        #expect(binnedNow.count == 1)
        #expect(binnedNow.first?.deletingLastPathComponent().standardizedFileURL == out.standardizedFileURL)
    }

    /// An updater whose install finishes at once and whose restart is counted, held
    /// by `convert` as the app holds it.
    private func updater(heldBy convert: ConvertService) -> UpdateService {
        let release = Release(version: AppVersion("99.0")!, notes: "", download: URL(string: "https://github.com/x.dmg")!,
                              sha256: String(repeating: "ab", count: 32))
        let updates = UpdateService(installing: .init(
            canReplace: { true }, install: { _ in },
            relaunch: { [unowned self] in
                relaunches += 1
                return true
            },
            recheck: .milliseconds(5)), offering: release)
        updates.holdsRestart = { convert.isWorking }
        return updates
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// Update installed mid-conversion, the app opened again, then Stop with the Bin
    /// slow to answer: one restart, once the cleanup is done.
    @Test func anUpdateRestartsOnceAfterAStopHasCleanedUp() async throws {
        defer { cleanUp() }
        let gate = Gate()
        let convert = service(sizer: gated(gate))
        convert.panelOpened()
        convert.stage(try pngs(2))
        convert.convert(to: .jpeg)
        while !(await gate.reached) { try await Task.sleep(for: .milliseconds(5)) }
        let updates = updater(heldBy: convert)
        updates.install()
        try await waitUntil { updates.state == .waitingToRestart(AppVersion("99.0")!) }
        #expect(!updates.reopened())

        binPaused = true
        convert.stop()
        await gate.open()
        await convert.job?.value
        #expect(convert.phase == .choosing)
        #expect(convert.isWorking)
        try await Task.sleep(for: .milliseconds(30))
        #expect(relaunches == 0)
        #expect(!updates.reopened())

        binPaused = false
        await updates.installTask?.value
        #expect(!convert.isWorking)
        #expect(binned.count == 1)
        #expect(relaunches == 1)
    }

    @Test func anUpdateRestartsOnceAfterAConversionFinishes() async throws {
        defer { cleanUp() }
        let gate = Gate()
        let convert = service(sizer: gated(gate))
        convert.panelOpened()
        convert.stage(try pngs(2))
        convert.convert(to: .jpeg)
        while !(await gate.reached) { try await Task.sleep(for: .milliseconds(5)) }
        let updates = updater(heldBy: convert)
        updates.install()
        try await waitUntil { updates.state == .waitingToRestart(AppVersion("99.0")!) }
        #expect(!updates.reopened())
        #expect(relaunches == 0)

        await gate.open()
        await convert.job?.value
        #expect(convert.phase == .finished)
        await updates.installTask?.value
        #expect(relaunches == 1)
    }

    @Test func undoSaysWhenTheBinRefuses() async throws {
        defer { cleanUp() }
        let convert = try await converted(1)
        binFails = true
        convert.undo()
        try await waitForBin()
        try await Task.sleep(for: .milliseconds(20))
        #expect(convert.phase == .failed("Couldn't move the new file to the Bin; it's where it was saved."))
    }
}

private extension ConvertService.Phase {
    var isFailed: Bool {
        if case .failed = self { true } else { false }
    }
}

/// An MKV on a disk that can go away is copied into the job's folder before it's read.
struct StagingTests {
    private let folder: URL
    private let source: URL

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        folder = root.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        source = root.appendingPathComponent("Film.mkv")
        try Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: source)
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    private func disk(builtIn: Bool = false, free: Int64? = 1 << 40,
                      copy: @escaping @Sendable (URL, URL, (Double) -> Void) throws -> Void = {
                          try Staging.chunkedCopy($0, to: $1, chunk: 1 << 20, progress: $2)
                      }) -> Staging.Disk {
        var disk = Staging.Disk.live
        disk.isInternal = { _ in builtIn }
        disk.freeSpace = { _ in free }
        disk.copy = copy
        return disk
    }

    private func scratchContents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    @Test func aFileOnTheMacsOwnDiskIsReadWhereItIs() throws {
        defer { cleanUp() }
        #expect(try Staging.stage(source, in: folder, disk: disk(builtIn: true)) == source)
        #expect(try scratchContents().isEmpty)
    }

    /// Once copied, the original can go away and the copy is still whole.
    @Test func aFileElsewhereIsCopiedFirst() throws {
        defer { cleanUp() }
        let original = try Data(contentsOf: source)
        nonisolated(unsafe) var steps: [Double] = []
        let copy = try Staging.stage(source, in: folder, disk: disk()) { steps.append($0) }
        #expect(copy.deletingLastPathComponent().path == folder.path)
        #expect(copy.lastPathComponent.hasPrefix("."))
        try FileManager.default.removeItem(at: source)
        #expect(try Data(contentsOf: copy) == original)
        #expect(steps.last == 1)
        #expect(steps.count > 1)
    }

    /// A read failure partway (the disk ejected) is a normal conversion error, and
    /// leaves nothing in the scratch folder.
    @Test func aFailedCopyIsAConversionErrorAndLeavesNothing() throws {
        defer { cleanUp() }
        let failing = disk { source, destination, _ in
            try Data("partial".utf8).write(to: destination)
            throw CocoaError(.fileReadUnknown)
        }
        #expect(throws: ConvertError.failed("Film.mkv")) { try Staging.stage(source, in: folder, disk: failing) }
        #expect(try scratchContents().isEmpty)
    }

    /// The source shrank (or grew) while it was copied: not a shorter film that looks
    /// fine, but a conversion error, with nothing left behind.
    @Test(arguments: [true, false])
    func aSourceThatChangesSizeDuringTheCopyFails(shrinks: Bool) throws {
        defer { cleanUp() }
        nonisolated(unsafe) var pieces = 0
        let changing = disk { source, destination, progress in
            try Staging.chunkedCopy(source, to: destination, chunk: 1 << 20, read: { handle, count in
                pieces += 1
                if shrinks { return pieces > 1 ? Data() : try handle.read(upToCount: count) }
                // Grows: after the real end, more keeps coming.
                return try handle.read(upToCount: count).flatMap { $0.isEmpty ? nil : $0 } ?? Data(count: count)
            }, progress: progress)
        }
        #expect(throws: ConvertError.failed("Film.mkv")) { try Staging.stage(source, in: folder, disk: changing) }
        #expect(try scratchContents().isEmpty)
    }

    @Test func notEnoughSpaceSaysSoBeforeCopying() throws {
        defer { cleanUp() }
        // Room for the copy, but not for the result as well.
        let tight = disk(free: 6_000_000 + Staging.headroom - 1, copy: { _, _, _ in Issue.record("shouldn't copy") })
        #expect(throws: ConvertError.noSpace("Film.mkv")) { try Staging.stage(source, in: folder, disk: tight) }
        #expect(try scratchContents().isEmpty)
        #expect(ConvertError.noSpace("Film.mkv").description.contains("free space"))
    }

    @Test func stopDuringTheCopyLeavesNothing() async throws {
        defer { cleanUp() }
        let task = Task { [source, folder] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try Staging.stage(source, in: folder, disk: disk())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try scratchContents().isEmpty)
    }
}

/// Stop pressed while macOS asks whether to allow control of Keynote, Numbers or
/// Pages, which the conversion launched: it quits again, but only that very run of
/// the app, never when someone has opened a document in it meanwhile, and never when
/// that can't be told.
@MainActor
struct IWorkLeavingTests {
    private static let ours = IWorkAutomation.Instance(pid: 501, started: Date(timeIntervalSince1970: 1_000))

    @MainActor
    private final class FakeApp {
        var running = [IWorkLeavingTests.ours]
        var windows: [pid_t: Bool?] = [501: false, 502: false]
        var terminated: [IWorkAutomation.Instance] = []
        /// Looks before the app has finished launching.
        var launchingLooks = 0
        /// Quit requests that can't go out (the app isn't answering yet) before one does.
        var refusedQuits = 0
        var quitRequests = 0
        var pauses = 0
        /// Runs at each pause, as time passes.
        var meanwhile: (FakeApp) -> Void = { _ in }

        var leaving: IWorkAutomation.Leaving {
            IWorkAutomation.Leaving(
                running: { _ in self.running }, hasWindows: { self.windows[$0] ?? nil },
                finishedLaunching: { _ in
                    guard self.launchingLooks == 0 else { self.launchingLooks -= 1; return false }
                    return true
                },
                terminate: {
                    self.quitRequests += 1
                    guard self.refusedQuits == 0 else { self.refusedQuits -= 1; return false }
                    self.terminated.append($0)
                    return true
                },
                pause: { self.pauses += 1; self.meanwhile(self) })
        }

        func quit() async -> Bool {
            await IWorkAutomation.quitIfUntouched(.keynote, launched: IWorkLeavingTests.ours, leaving: leaving)
        }
    }

    @Test func quitsAnUntouchedRunItLaunched() async {
        let app = FakeApp()
        #expect(await app.quit())
        #expect(app.terminated == [Self.ours])
    }

    @Test func leavesItOpenWithADocumentOpenedDuringTheWait() async {
        let app = FakeApp()
        app.windows[501] = true
        #expect(!(await app.quit()))
        #expect(app.terminated.isEmpty)
    }

    @Test func leavesItOpenWhenUnsure() async {
        let app = FakeApp()
        app.windows[501] = .some(nil)
        #expect(!(await app.quit()))
        #expect(app.terminated.isEmpty)
    }

    /// Quit and reopened during the wait: the new run is the user's, even with no
    /// window yet, and even if it got the same pid.
    @Test func leavesAReplacementRunAlone() async {
        let app = FakeApp()
        app.running = [IWorkAutomation.Instance(pid: 502, started: Date(timeIntervalSince1970: 2_000))]
        #expect(!(await app.quit()))
        app.running = [IWorkAutomation.Instance(pid: 501, started: Date(timeIntervalSince1970: 2_000))]
        #expect(!(await app.quit()))
        #expect(app.terminated.isEmpty)
    }

    /// Our own launch: the run it started is ours, and quits on Stop when windowless.
    @Test func aRunThisLaunchStartedIsOwned() async {
        let app = FakeApp()
        var leaving = app.leaving
        leaving.now = { Date(timeIntervalSince1970: 999) }
        leaving.launch = { _ in IWorkLeavingTests.ours }
        let owned = await IWorkAutomation.launchOwned(at: URL(fileURLWithPath: "/Applications/Keynote.app"),
                                                      leaving: leaving)
        #expect(owned == Self.ours)
        #expect(await app.quit())
        #expect(app.terminated == [Self.ours])
    }

    /// The user opened the app between the check and the launch: the launch reaches
    /// their run, which started earlier, so it isn't ours and is never quit.
    @Test func aRunTheUserStartedFirstIsntOwned() async {
        let app = FakeApp()
        var leaving = app.leaving
        leaving.now = { Date(timeIntervalSince1970: 1_500) }
        leaving.launch = { _ in IWorkLeavingTests.ours }
        #expect(await IWorkAutomation.launchOwned(at: URL(fileURLWithPath: "/Applications/Keynote.app"),
                                                  leaving: leaving) == nil)
        leaving.launch = { _ in nil }
        #expect(await IWorkAutomation.launchOwned(at: URL(fileURLWithPath: "/Applications/Keynote.app"),
                                                  leaving: leaving) == nil)
        #expect(app.terminated.isEmpty)
    }

    /// Stop right after the launch, before the app answers Apple events (seen on a
    /// Mac: Stop 50 ms before Keynote could take a quit, and nothing was sent): it
    /// waits until the app has finished launching, from a task that's already
    /// cancelled, and the run it launched is asked to quit exactly once.
    @Test func stopRightAfterTheLaunchQuitsItOnceItCanTakeIt() async {
        let app = FakeApp()
        app.launchingLooks = 3
        app.refusedQuits = 1
        let stopped = Task { @MainActor in
            await app.quit()
        }
        stopped.cancel()
        #expect(await stopped.value)
        #expect(app.terminated == [Self.ours])
        // Not asked while launching; then one refused request and one that went out.
        #expect(app.quitRequests == 2)
        #expect(app.pauses == 4)
    }

    /// Someone opens a document in it while it finishes launching: left open.
    @Test func leavesItOpenIfTouchedWhileItFinishesLaunching() async {
        let app = FakeApp()
        app.launchingLooks = 5
        app.meanwhile = { if $0.pauses == 2 { $0.windows[501] = true } }
        #expect(!(await app.quit()))
        #expect(app.quitRequests == 0)
        #expect(app.terminated.isEmpty)
    }

    /// Never able to take a quit: gives up after `quitTries` looks rather than for ever.
    @Test func givesUpOnAnAppThatNeverFinishesLaunching() async {
        let app = FakeApp()
        app.launchingLooks = .max
        #expect(!(await app.quit()))
        #expect(app.pauses == IWorkAutomation.quitTries - 1)
        #expect(app.terminated.isEmpty)
    }

    @Test func nothingToDoOnceItHasGone() async {
        let app = FakeApp()
        app.running = []
        #expect(!(await app.quit()))
        #expect(app.terminated.isEmpty)
    }
}

/// A Keynote, Numbers or Pages file that iCloud has moved off the Mac is judged by its
/// name, without reading it (which would wait for the download).
struct IWorkDatalessTests {
    @Test func aDatalessFileIsntRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Text, which a read would turn down (a private key named .key, say).
        let text = folder.appendingPathComponent("Talk.key")
        try Data("-----BEGIN PRIVATE KEY-----".utf8).write(to: text)
        let zip = folder.appendingPathComponent("Budget.numbers")
        try Data("PK\u{3}\u{4}".utf8).write(to: zip)

        nonisolated(unsafe) var asked: [String] = []
        let evicted: (URL) -> Bool = { asked.append($0.lastPathComponent); return true }
        let local: (URL) -> Bool = { _ in false }
        #expect(ConvertCatalog.isIWorkDocument(text, isDataless: evicted))
        #expect(asked == ["Talk.key"])
        #expect(!ConvertCatalog.isIWorkDocument(text, isDataless: local))
        #expect(ConvertCatalog.isIWorkDocument(zip, isDataless: local))
    }

    @Test func anOrdinaryFileIsntDataless() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).key")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(ConvertCatalog.isDataless(file) == false)
        #expect(ConvertCatalog.isDataless(file.appendingPathExtension("missing")) == nil)
    }

    /// A link named Talk.key to a file iCloud has moved off the Mac: the target is
    /// what's checked, and nothing is read.
    @Test func aLinkToADatalessFileIsntReadEither() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("Cloud.bin")
        try Data("-----BEGIN PRIVATE KEY-----".utf8).write(to: target)
        let link = folder.appendingPathComponent("Talk.key")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        nonisolated(unsafe) var checked: [String] = []
        nonisolated(unsafe) var read: [String] = []
        let reader: (URL) -> Data? = { read.append($0.lastPathComponent); return Data("--".utf8) }
        #expect(ConvertCatalog.isIWorkDocument(link, isDataless: { url in
            checked.append(url.lastPathComponent)
            return url.lastPathComponent == "Cloud.bin"
        }, firstBytes: reader))
        #expect(checked == ["Cloud.bin"])
        #expect(read.isEmpty)

        // Downloaded, the link is read through, and the text isn't a presentation.
        #expect(!ConvertCatalog.isIWorkDocument(link, isDataless: { _ in false }, firstBytes: reader))
        #expect(read == ["Cloud.bin"])
        // No telling: by name, unread.
        #expect(ConvertCatalog.isIWorkDocument(link, isDataless: { _ in nil }, firstBytes: reader))
        #expect(read == ["Cloud.bin"])
    }
}

/// A stop waits for the script's process to be gone, so nothing it was sending can
/// reach (and relaunch) an app the conversion is about to quit. A plain shell stands
/// in for osascript: no Apple events.
struct OsascriptStopTests {
    @Test func stopWaitsForTheChildAndKillsOneThatIgnoresSIGTERM() async {
        let started = Date()
        let task = Task {
            await Osascript.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                arguments: ["-c", "trap '' TERM; echo started; exec sleep 30"], deadline: 60)
        }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let result = await task.value
        // Killed after the grace period rather than left to run its 30 seconds.
        #expect(result == nil)
        #expect(Date().timeIntervalSince(started) < Osascript.killGrace + 10)
    }

    @Test func aChildThatHonoursSIGTERMGoesAtOnce() async {
        let started = Date()
        let task = Task {
            await Osascript.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                arguments: ["-c", "exec sleep 30"], deadline: 60)
        }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        #expect(await task.value == nil)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func outputComesBackAsBefore() async {
        let result = await Osascript.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: ["-c", "printf ' ok \\n'"], deadline: 10)
        #expect(result == "ok")
    }
}
