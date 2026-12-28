import AppKit
import Foundation
import Synchronization
import Testing
@testable import YihaosNotch

/// Made-up pages that would load something from "web.test", in every way there is to write it.
struct OfflineHTMLTests {
    static let loading = [
        // Pictures.
        #"<img src="http://web.test/a.png">"#,
        #"<IMG SRC=HTTPS://web.test/a.png>"#,
        #"<img src='//web.test/a.png'/>"#,
        #"<img src="\\web.test\a.png">"#,
        #"<img src="/\web.test/a.png">"#,
        #"<img alt="a > b" src="http://web.test/a.png">"#,
        #"<img alt='>' title=">" src=http://web.test/a.png>"#,
        #"<img src="&#104;ttp://web.test/a.png">"#,
        #"<img src="&#x68;&#x74tp&colon;&sol;&sol;web.test/a.png">"#,
        #"<img src="&sol;&#47;web.test/a.png">"#,
        "<img src=\"ht\ntp:/&Tab;/web.test/a.png\">",
        "<img src=\" \u{1} http://web.test/a.png\">",
        #"<img src="http:web.test/a.png">"#,
        #"<img src="ftp://web.test/a.png">"#,
        #"<img src="file://web.test/share/a.png">"#,
        #"<img src="file:////web.test/share/a.png">"#,
        #"<img/src="http://web.test/a.png"/onerror="x">"#,
        #"<img src="http://web.test/a.png" src="a.png">"#,
        #"<img src="a.png" srcset="http://web.test/a.png 2x, b.png 1x">"#,
        #"<img src="a.png" lowsrc="http://web.test/a.png" dynsrc="http://web.test/a.avi" longdesc="http://web.test/">"#,
        #"<img src="a.png" data-src="http://web.test/a.png" onload="fetch('http://web.test/')">"#,
        #"<picture><source srcset="//web.test/a.webp"><img src="a.png"></picture>"#,
        #"<img src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'%3E%3Cimage href='http://web.test/a.png'/%3E%3C/svg%3E">"#,
        #"<input type="image" src="http://web.test/a.png">"#,
        #"<table background="http://web.test/a.png"><tr><td background=//web.test/b.png>x</td></tr></table>"#,
        #"<svg><image xlink:href="http://web.test/a.png"/><image href="http://web.test/a.png"/><use href="//web.test/a.svg#x"/></svg>"#,
        #"<svg><rect fill="url(http://web.test/a.svg#x)"/><animate attributeName="href" to="http://web.test/a.png"/></svg>"#,
        // Sound, film and frames.
        #"<video poster="http://web.test/a.png" src="http://web.test/a.mp4"><source src="http://web.test/a.mp4"><track src="//web.test/a.vtt"></video>"#,
        #"<audio src="http://web.test/a.mp3"></audio><bgsound src="http://web.test/a.mid">"#,
        #"<iframe src="http://web.test/"></iframe><iframe srcdoc="<img src=http://web.test/a.png>"></iframe>"#,
        #"<object data="http://web.test/a.swf"><param name="movie" value="x"><embed src="http://web.test/a.swf"></object>"#,
        #"<embed src="http://web.test/a.swf">"#,
        #"<applet codebase="http://web.test/" code="a.class"></applet>"#,
        #"<v:rect><v:imagedata src="http://web.test/a.png" o:href="http://web.test/b.png"/><v:fill src="//web.test/c.png"/></v:rect>"#,
        // The page itself.
        #"<base href="http://web.test/"><img src="a.png">"#,
        #"<meta http-equiv="refresh" content="0; url=http://web.test/">"#,
        #"<META CONTENT="0;URL=http://web.test/" HTTP-EQUIV=Refresh>"#,
        #"<link rel="stylesheet" href="http://web.test/a.css"><link rel=preload as=image href=//web.test/a.png>"#,
        #"<script src="http://web.test/a.js"></script><script>new Image().src = "http://web.test/a.png"</script>"#,
        #"<form action="http://web.test/"><button formaction="http://web.test/">x</button></form>"#,
        #"<a href="http://link.test/" ping="http://web.test/">x</a>"#,
        #"<p cite="http://web.test/" manifest="http://web.test/" profile="http://web.test/">x</p>"#,
        // Styles.
        #"<style>@import url(http://web.test/a.css); p { color: red }</style>"#,
        #"<style>@import "http://web.test/a.css"</style>"#,
        #"<style>@IMPORT 'http://web.test/a.css' screen;</style>"#,
        #"<style>@\69mport "http://web.test/a.css";</style>"#,
        #"<style>p { background: url( "http://web.test/a.png" ) red }</style>"#,
        #"<style>p { background: URL(//web.test/a.png) }</style>"#,
        #"<style>p { background: \75\72\6c(http://web.test/a.png) }</style>"#,
        #"<style>p { background: url(\68ttp://web.test/a.png) }</style>"#,
        #"<style>p { background: url("http:\/\/web.test/a.png") }</style>"#,
        #"<style>p { background: image-set("http://web.test/a.png" 1x) }</style>"#,
        #"<style>@font-face { font-family: x; src: local("x"), url(http://web.test/a.woff) }</style>"#,
        #"<style>/* url(http://web.test/a.png) */ p { color: red }</style>"#,
        #"<style><!-- p { background: url(http://web.test/a.png) } --></style>"#,
        #"<p style="background-image: url(http://web.test/a.png)">x</p>"#,
        #"<p style='background: url("http://web.test/a.png")'>x</p>"#,
        #"<p style="background: url(&quot;http://web.test/a.png&quot;)">x</p>"#,
        #"<p style="background: u&#114;l(http://web.test/a.png)">x</p>"#,
        #"<li style="list-style: url(//web.test/a.png)">x</li>"#,
        // Hidden from one reader and not from another.
        #"<!--[if mso]><img src="http://web.test/a.png"><![endif]-->"#,
        #"<!--[if gte vml 1]><v:imagedata src="http://web.test/a.png"/><![endif]--><![if !vml]><img src="http://web.test/a.png"><![endif]>"#,
        #"<!-- --!><img src="http://web.test/a.png">"#,
        #"<!--><img src="http://web.test/a.png">-->"#,
        #"<title><img src="http://web.test/a.png"></title>"#,
        #"<textarea><img src="http://web.test/a.png"></textarea>"#,
        #"<noscript><img src="http://web.test/a.png"></noscript>"#,
        #"<style></style ><img src="http://web.test/a.png">"#,
        #"<x <img src="http://web.test/a.png">"#,
        #"<!DOCTYPE html [<!ENTITY x SYSTEM "http://web.test/a.dtd">]>"#,
        #"<!DOCTYPE html SYSTEM "http://web.test/a.dtd">"#,
        #"<?xml-stylesheet href="http://web.test/a.css"?>"#,
    ]

    @Test(arguments: loading.indices) func nothingToLoadIsLeft(_ index: Int) {
        let page = "<html><body><p>Before</p>\(Self.loading[index])<p>After</p></body></html>"
        let offline = TextSystem.offline(page)
        #expect(!offline.lowercased().contains("web.test"), "\(offline)")
        #expect(offline.contains("<p>Before</p>") && offline.contains("<p>After</p>"), "\(offline)")
        // Once is enough.
        #expect(TextSystem.offline(offline) == offline)
    }

    /// A page that never ends its last tag, comment or style.
    @Test(arguments: [#"<img src="http://web.test/a.png"#, "<img src=http://web.test/a.png", "<!-- http://web.test/", "<style>p{background:url(http://web.test/a.png",
                      "<style>@import 'http://web.test/a.css", "<script>http://web.test/", "<iframe src=http://web.test/>", "<img src=\"a.png\" alt='http://web.test/"])
    func whatIsCutOffIsntLeftEither(end: String) {
        let offline = TextSystem.offline("<p>Before</p>" + end)
        #expect(offline.hasPrefix("<p>Before</p>") && !offline.contains("web.test"), "\(offline)")
    }

    /// Ordinary links are only followed when someone clicks them.
    @Test func whatLoadsNothingStays() {
        for kept in [#"<a href="http://link.test/?a=1&b=2&copy=3">x</a>"#, #"<a href="mailto:a@link.test">x</a>"#, #"<map name="m"><area href="//link.test/"></map>"#,
                     #"<img src="data:image/png;base64,iVBORw0KGgo//8=" alt="A chart">"#, #"<img src="pictures/a%20b.png" width="10" height="20">"#,
                     #"<img src="../a.png">"#, #"<img src="/a.png">"#, #"<img src="file:///tmp/a.png">"#, #"<img src="caf&eacute;.png">"#, #"<img src="a.png?x=1&amp;y=2">"#,
                     #"<img src="a.png" srcset="b.png 2x">"#, ##"<table background="a.png"><tr><td colspan="2" bgcolor="#ffeeee" valign="top">x</td></tr></table>"##,
                     #"<p style="background: url(a.png) red; font: 12pt 'Times'" class="x" lang="de">x</p>"#,
                     #"<style type="text/css">@page { margin: 2cm } ul > li { background: url('a.png') } p::before { content: "\201C" }</style>"#,
                     #"<img src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'%3E%3Crect width='9'/%3E%3C/svg%3E">"#,
                     #"<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://www.w3.org/TR/html4/strict.dtd">"#,
                     #"<html xmlns:o="urn:schemas-microsoft-com:office:office" xmlns="http://www.w3.org/TR/REC-html40">"#,
                     #"<meta name="author" content="A. Writer"><meta charset="utf-8">"#, "5 &lt; 6 &amp; 7 &gt; 6, “caf&eacute;”"] {
            #expect(TextSystem.offline(kept) == kept)
        }
        // Not what somebody wrote about, either: written so that nothing takes it for a tag.
        #expect(TextSystem.offline(#"<p title="<img src=http://link.test/a.png>">x</p>"#) == #"<p title="&lt;img src=http://link.test/a.png&gt;">x</p>"#)
        #expect(TextSystem.offline("Is 5 < 6? See http://link.test/ or <b>url(x)</b>") == "Is 5 &lt; 6? See http://link.test/ or <b>url(x)</b>")
    }

    static let messy = [
        "<p>One<b>two<i>three</b>four</i>five<p>Six<div>seven</p>eight</div>nine",
        "<table><tr><td>One<td>Two<tr><td>Three<table><tr><td>Inner</table>four</table>five",
        "<ul><li>One<li>Two<ul><li>Three</ul><li>Four</ol>five</ul>six",
        "One < two <3 four <5> </ six & seven &amp; eight &lt;b&gt; nine",
        "<h1>One</h2><p align=center>Two<br/>three</br>four<hr>five<font color=red size=+1>six",
        "<p title='a > b'>One</p><p title=\"it's\">Two</p><p title=a\"b>Three</p>",
        "<div><!-- one -->Two<!-- <b>three</b> -->four<!---->five</div>",
        "<pre>  One\n    two\n</pre><p>  three   four\n five</p>",
        "<title>Name &amp; address</title><body>One<body bgcolor=yellow>two</body>three</html>four",
        "<p>合同<b>到期</p>前</b>一个月<img src=missing.png alt='图'>通知🙂</p>",
        "<dl><dt>One<dd>Two<dt>Three</dl><blockquote>Four<p>Five</blockquote></blockquote>six",
        "<o:p>One</o:p><st1:place w:st=\"on\">Two</st1:place><custom-tag>Three</custom-tag>",
        "<a href='#x'>One<a href=\"http://link.test/\">Two</a>three</a><select><option>Four<option>Five</select>",
        "<style><!--\np { color: #336699 }\nb { font-size: 20pt }\n--></style><p>One <b>two</b></p>",
        "<p>One<strange=\"x\" style=\"color: #336699\">two</strange=\"x\">three</p>",
        "<style>p { color: #336699; margin-left: 20px } b > i { font-size: 20pt }</style><p>One <b>two <i>three</i></b></p>",
    ]

    /// Badly nested pages read the same as before, in words and in looks.
    @Test @MainActor func messyPagesReadTheSame() throws {
        for page in Self.messy {
            func read(_ html: String) throws -> NSAttributedString {
                try NSAttributedString(data: Data(html.utf8), options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue],
                                       documentAttributes: nil)
            }
            let (before, after) = (try read(page), try read(TextSystem.offline(page)))
            #expect(after.string == before.string && !after.string.isEmpty)
            #expect(after.length == before.length && looks(after) == looks(before), "\(page)")
        }
    }

    /// Fonts, colours and links, piece by piece.
    private func looks(_ text: NSAttributedString) -> [String] {
        var looks: [String] = []
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            let font = attributes[.font] as? NSFont
            let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle
            looks.append("\(range) \(font?.fontName ?? "") \(font?.pointSize ?? 0) \(attributes[.foregroundColor] ?? "") \(attributes[.link] ?? "") "
                + "\(paragraph?.alignment.rawValue ?? 0) \(paragraph?.headIndent ?? 0) \(paragraph?.textBlocks.count ?? 0) \(paragraph?.textLists.count ?? 0)")
        }
        return looks
    }

    /// A long page is gone through off the main thread, which only waits for macOS's reader, also
    /// when the main thread asks. The conversion gets a queue of its own, and that has to do the
    /// work. (How long the main thread was held up says little here: other tests do that too.)
    @Test(.timeLimit(.minutes(2))) func goingThroughALongPageHoldsNothingUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineHTMLTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let html = "<p>Words</p>" + String(repeating: #"<script src="http://web.test/a.js">let a = "<p>no</p>"</script>"#, count: 10_000)
        let page = folder.appendingPathComponent("page.html"), out = folder.appendingPathComponent("page.txt")
        try Data(html.utf8).write(to: page)
        let taken = CountingQueue.processorTime { _ = TextSystem.offline(html) }
        let queue = CountingQueue()
        try await Task(executorPreference: queue) { try await toText(page, out: out) }.value
        #expect(queue.worked >= taken / 2, "\(queue.worked) ms off the main thread, and going through it takes \(taken) ms")
        #expect(try String(contentsOf: out, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "Words")
    }

    @MainActor private func toText(_ page: URL, out: URL) async throws {
        _ = try await Documents.convert(page, to: .text, useWord: false, out: out)
    }

    /// All of it through macOS's reader, with a server listening: it hears nothing.
    /// (Word itself isn't opened in any test.)
    @Test func readingThePagesAsksTheWebForNothing() async throws {
        let server = try DeafServer()
        defer { server.stop() }
        // It does hear.
        #expect(server.isReached())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineHTMLTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = Self.loading.joined(separator: "\n<p>And</p>\n").replacing("web.test", with: "127.0.0.1:\(server.port)")
        for ending in ["html", "shtml", "log"] {
            let page = folder.appendingPathComponent("page.\(ending)"), out = folder.appendingPathComponent("page.txt")
            try "<!DOCTYPE html><html><body><p>Before</p>\(body)<p>After</p></body></html>".write(to: page, atomically: true, encoding: .utf8)
            _ = try await Documents.convert(page, to: .text, useWord: false, out: out)
            let text = try String(contentsOf: out, encoding: .utf8)
            #expect(text.contains("Before") && text.contains("After"), "\(text)")
            // What Word would be given has nothing of it either.
            let copy = folder.appendingPathComponent("copy.\(ending)")
            try WordAutomation.copy(page, to: copy)
            #expect(try !String(contentsOf: copy, encoding: .utf8).contains("127.0.0.1"))
            try FileManager.default.removeItem(at: copy)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.connections == 1)
    }
}

/// Listens on this Mac only, counts who calls, and never answers.
private final class DeafServer: Sendable {
    let port: UInt16
    private let socket: Int32
    private let calls = Mutex(0)
    var connections: Int { calls.withLock { $0 } }

    init() throws {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        self.socket = socket
        var address = Self.address(port: 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isListening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, size) == 0 && listen(socket, 50) == 0 && getsockname(socket, $0, &size) == 0
            }
        }
        guard isListening else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while case let caller = accept(socket, nil, nil), caller >= 0 {
                calls.withLock { $0 += 1 }
                close(caller)
            }
        }
    }

    /// Calls it once.
    func isReached() -> Bool {
        let caller = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(caller) }
        var address = Self.address(port: port)
        let isConnected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(caller, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        for _ in 0..<100 where connections == 0 { usleep(10_000) }
        return isConnected && connections == 1
    }

    func stop() { close(socket) }

    private static func address(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }
}

/// Runs what a task does off the main thread, and counts the processor time that takes, in
/// milliseconds. That stays the same however busy the Mac is.
private final class CountingQueue: TaskExecutor {
    private let queue = DispatchQueue(label: "CountingQueue")
    private let total = Mutex(0.0)
    var worked: Double { total.withLock { $0 } }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { [self] in
            let spent = Self.processorTime { job.runSynchronously(on: asUnownedTaskExecutor()) }
            total.withLock { $0 += spent }
        }
    }

    static func processorTime(_ work: () -> Void) -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000
    }
}
