import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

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

    /// A link that would run something keeps only its words.
    @Test func onlyLinksToPlacesStay() {
        let html = MarkdownHTML.body("[a](javascript:alert(1)) [b](JavaScript:x) [c](data:text/html,x) [d](https://link.test/) [e](mailto:a@link.test) [f](b.md)", base: nil)
        #expect(html.matches(of: /<a href="([^"]*)">/).map { String($0.output.1) } == ["https://link.test/", "mailto:a@link.test", "b.md"])
        #expect(html.contains("a b c "))
    }

    /// The words stay, however deep.
    @Test func quotesEndSomewhere() {
        let html = MarkdownHTML.body(String(repeating: ">", count: 2000) + " Words", base: nil)
        #expect(html.contains("Words") && html.matches(of: /<blockquote>/).count == 50)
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
