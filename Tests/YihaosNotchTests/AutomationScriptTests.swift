import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// The AppleScript sent to Keynote, Numbers and Pages, as text, and its steps, which are run with a
/// list standing in for the app. Nothing is sent to any app.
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
                       IWorkAutomation.openScript(bundleID: app.bundleIDs[0]),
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
        #expect(script.contains("saving no"))
        #expect(!script.contains("save theDoc"))
        #expect(script.contains("if (count of documents) is 0 then quit\n"))
        #expect(!script.contains("quit saving"))
        // Never by its place, which is another's once something opens.
        for word in ["document i", "document 1", "front document", "last document", "active document"] { #expect(!script.contains(word)) }
        #expect(script.components(separatedBy: "first document").count == script.components(separatedBy: "first document whose id is ").count)
        // macOS refusing to let the notch control the app is told apart.
        #expect(script.contains("-1743"))
        #expect(IWorkAutomation.readyScript(bundleID: "com.apple.Pages", launching: true)
            .contains(#"if errorNumber is -1743 then return "denied""#))
        // Both take the same first, and never a name.
        let copy = URL(fileURLWithPath: "/nowhere/A plan.docx")
        #expect(IWorkAutomation.arguments(copy: copy, id: "A", quitting: true) == ["/nowhere/A plan.docx", "imported", "A", "quit"])
        #expect(["a.pages", "a.KEY", "a.numbers"].allSatisfy { IWorkAutomation.kind(of: URL(fileURLWithPath: "/nowhere/\($0)")) == "own" })
        #expect(script.contains("on exportOurs(ourPlaces, docKind, docId, quitting, outPath, exportKind)"))
        #expect(script.contains("on tidy(ourPlaces, docKind, docId, quitting)"))
        #expect(!script.contains("name of"))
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
    /// has quit, never start it again: what they begin with checks first that it's running,
    /// and none launches it. (What asks the app is only called from those.)
    @Test(arguments: [ConvertApp.keynote, .numbers, .pages])
    func laterScriptsNeverLaunchTheApp(app: ConvertApp) throws {
        let id = app.bundleIDs[0]
        let guardLine = #"if not (application id "\#(id)" is running) then return"#
        for script in [IWorkAutomation.handlers(bundleID: id), IWorkAutomation.openScript(bundleID: id), IWorkAutomation.script(for: app, bundleID: id)] {
            #expect(!script.contains("to launch"))
            // What asks the app is only called from the steps, and those look first.
            let asking: Set = ["isRunning", "openCopy", "openIds", "placeOf", "closeOurs", "quitIfEmpty", "exportDoc"]
            let all = handlers(in: script)
            #expect(Set(all.filter { $0.body.contains("application id") }.map(\.name)).isSubset(of: asking))
            for name in ["openOurs", "exportOurs", "tidy"] {
                let body = try #require(all.first { $0.name == name }?.body)
                #expect(body.split(separator: "\n").first { !$0.hasPrefix("--") }?.hasPrefix("if not my isRunning() then return") == true, "\(name)")
            }
            #expect(all.first { $0.name == "closeByPlace" }?.body.hasPrefix("repeat 5 times\nif not my isRunning() then return\n") == true)
        }
        #expect(IWorkAutomation.handlers(bundleID: id).contains("on isRunning()\n    return application id \"\(id)\" is running\n"))
        // The ready script checks again on every try, not just at the start.
        let waiting = IWorkAutomation.readyScript(bundleID: id, launching: false)
        #expect(waiting.components(separatedBy: guardLine).count - 1 == 2)
        // Only a conversion that didn't launch the app itself asks the script to.
        #expect(IWorkAutomation.readyScript(bundleID: id, launching: true)
            .contains(#"tell application id "\#(id)" to launch"#))
    }

    private static let place = "/Users/someone/Library/Caches/com.yihao.YihaosNotch/Pages/ID/Report"

    /// What's open: its id and where it is, "" for one that has no place yet.
    struct Open {
        let id: String, place: String
        init(_ id: String, _ place: String = "") { (self.id, self.place) = (id, place) }
    }

    /// A conversion: the id the app gives for the copy (nil if it doesn't answer), and what's open each
    /// time the script looks. It looks once after opening, before and after exporting, and to clean up.
    struct Case {
        var note: String, id: String?, looks: [[Open]]
        var known: [String] = [], kind = "imported", exportFails = false
        /// What the script says, which ids it exports and closes, and whether the app quits.
        var expected: String
    }

    /// Runs the steps themselves for each case, with these handlers in place of the app's. After a
    /// failure cleans up as the app does, and whatever happened, twice more.
    private func outcomes(_ cases: [Case], place: String) async throws -> [String] {
        func list(_ texts: [String]) -> String { "{" + texts.map { "\"\($0)\"" }.joined(separator: ", ") + "}" }
        func lines(_ texts: [String]) -> String { texts.isEmpty ? "\"\"" : texts.map { "\"\($0)\"" }.joined(separator: " & linefeed & ") }
        func looks(_ looks: [[Open]]) -> String { "{" + looks.map { "{\(list($0.map(\.id))), \(list($0.map(\.place)))}" }.joined(separator: ", ") + "}" }
        // Without the waiting itself.
        let script = IWorkAutomation.steps.replacingOccurrences(of: "delay 1\n", with: "delay 0.001\n") + """

            property coming : {}
            property looked : 0
            property ids : {}
            property placesOf : {}
            property answer : ""
            property failing : false
            property exported : {}
            property closed : {}
            property hasQuit : false

            on isRunning()
                return not hasQuit
            end isRunning

            on openCopy(ourPath)
                if ourPath is not "\(place)" then error "another file"
                if answer is "" then error "timed out" number -1712
                return answer
            end openCopy

            on openIds()
                if looked < (count of coming) then set looked to looked + 1
                set {nowIds, nowPlaces} to item looked of coming
                set {ids, placesOf} to {{}, {}}
                repeat with i from 1 to count of nowIds
                    if closed does not contain item i of nowIds then
                        set ids to {item i of nowIds} & ids
                        set placesOf to {item i of nowPlaces} & placesOf
                    end if
                end repeat
                return ids
            end openIds

            on placeOf(docId)
                repeat with i from 1 to count of ids
                    if item i of ids is docId then return item i of placesOf
                end repeat
                error "no such document" number -1728
            end placeOf

            on exportDoc(docId, outPath, exportKind)
                set end of exported to docId
                if failing then error "can't export"
            end exportDoc

            on closeOurs(docId)
                my placeOf(docId)
                set end of closed to docId
            end closeOurs

            on quitIfEmpty()
                if my openIds() is {} then set hasQuit to true
            end quitIfEmpty

            on outcome(someLooks, someAnswer, known, docKind, fails)
                set {coming, answer, failing} to {someLooks, someAnswer, fails}
                set {looked, exported, closed, hasQuit} to {0, {}, {}, false}
                set {said, docId} to {my openOurs("\(place)", docKind, known), ""}
                if said starts with "opened" then
                    set docId to paragraph 2 of said
                    set said to my exportOurs("\(place)", docKind, docId, "quit", "/nowhere", "pdf")
                end if
                repeat 2 times
                    my tidy("\(place)", docKind, docId, "quit")
                end repeat
                set AppleScript's text item delimiters to " "
                return said & "|" & (exported as text) & "|" & (closed as text) & "|" & hasQuit
            end outcome

            on run argv
                set found to {}
            \(cases.map { "    set end of found to my outcome(\(looks($0.looks)), \"\($0.id ?? "")\", \(lines($0.known)), \"\($0.kind)\", \($0.exportFails))" }.joined(separator: "\n"))
                set AppleScript's text item delimiters to linefeed
                return found as text
            end run
            """
        return try #require(await Osascript.run(script, deadline: 60)).components(separatedBy: "\n")
    }

    /// Whatever opens, closes or moves between two looks, only the document the app opened for this
    /// conversion is exported, and only that one is closed, once.
    @Test func onlyItsOwnDocumentIsExportedAndClosed() async throws {
        let place = Self.place + ".docx", mine = "/Users/someone/Library/Mobile Documents/Pages/Report.pages"
        let a = Open("A"), b = Open("B"), placed = Open("A", place), other = Open("T", mine)
        var cases = [
            Case(note: "alone", id: "A", looks: [[a]], expected: "ok|A|A|true"),
            Case(note: "somebody's import, all along", id: "A", looks: [[b, a, other]], expected: "ok|A|A|false"),
            Case(note: "somebody's import comes during the export", id: "A", looks: [[a], [a], [a, b]], expected: "ok|A|A|false"),
            Case(note: "ours never shows, somebody's does", id: "A", looks: [[b]], expected: "not sure|||false"),
            Case(note: "ours gone before the export", id: "A", looks: [[a], [b]], expected: "not sure|||false"),
            Case(note: "ours gone during the export", id: "A", looks: [[a], [a], [b]], expected: "not sure|A||false"),
            Case(note: "ours gone before the clean-up", id: "A", looks: [[a], [a], [a], [b]], expected: "ok|A||false"),
            Case(note: "ours gone, nothing else open", id: "A", looks: [[a], [a], [a], []], expected: "ok|A||true"),
            Case(note: "somebody saved ours before the export", id: "A", looks: [[a], [Open("A", mine)]], expected: "not sure|||false"),
            Case(note: "somebody saved ours during the export", id: "A", looks: [[a], [a], [Open("A", mine)]], expected: "not sure|A||false"),
            Case(note: "somebody saved ours before the clean-up", id: "A", looks: [[a], [a], [a], [Open("A", mine)]], expected: "ok|A||false"),
            Case(note: "the export fails", id: "A", looks: [[a, b]], exportFails: true, expected: "can't export|A|A|false"),
            Case(note: "the export fails, ours gone", id: "A", looks: [[a, b], [a, b], [b]], exportFails: true, expected: "can't export|A||false"),
            Case(note: "one that was open before", id: "A", looks: [[a, b]], known: ["B", "A"], expected: "not open|||false"),
            Case(note: "part of an id that was", id: "A", looks: [[a, b]], known: ["B", "AB"], expected: "ok|A|A|false"),
            Case(note: "two with one id", id: "A", looks: [[a, Open("A", mine)]], expected: "not sure|||false"),
            // No answer, or a stop before it: a name says nothing, only the place does.
            Case(note: "no answer, somebody's import", id: nil, looks: [[b]], expected: "not open: timed out|||false"),
            Case(note: "no answer, ours comes late without a place", id: nil, looks: [[b], [b], [a, b]], expected: "not open: timed out|||false"),
            Case(note: "no answer, ours comes late", id: nil, looks: [[b], [b], [b, placed]], expected: "not open: timed out||A|false"),
        ]
        // The apps' own documents have a place from the start.
        for var own in [
            Case(note: "alone", id: "A", looks: [[placed]], expected: "ok|A|A|true"),
            Case(note: "a folder", id: "A", looks: [[Open("A", place + "/"), b]], expected: "ok|A|A|false"),
            Case(note: "the original open too, and an import", id: "A", looks: [[other, placed, b]], expected: "ok|A|A|false"),
            Case(note: "without a place", id: "A", looks: [[a]], expected: "not sure|||false"),
            Case(note: "in another folder", id: "A", looks: [[Open("A", "/Volumes/Disk" + place), Open("B", place + "/Report.docx"), Open("C", place.uppercased())]],
                 expected: "not sure|||false"),
            Case(note: "the export fails, somebody's import comes", id: "A", looks: [[placed], [placed], [placed, b]], exportFails: true,
                 expected: "can't export|A|A|false"),
            Case(note: "no answer", id: nil, looks: [[b, placed]], expected: "not open: timed out||A|false"),
        ] {
            own.kind = "own"
            cases.append(own)
        }
        let found = try await outcomes(cases, place: place)
        #expect(found.count == cases.count)
        for (one, outcome) in zip(cases, found) { #expect(outcome == one.expected, "\(one.kind), \(one.note)") }
    }

    /// The app itself around those steps. Stopped before the app has answered: nothing is waited for, and the
    /// document it opens after all is the one that's closed.
    @Test(.timeLimit(.minutes(1)), arguments: ["stopped", "opened", "not open: timed out", "no file"])
    func whatTheAppAnswersIsWhatIsClosed(how: String) async throws {
        let files = FileManager.default, job = files.temporaryDirectory.appendingPathComponent("IWorkOpening-\(UUID().uuidString)")
        try files.createDirectory(at: job, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: job) }
        let copy = job.appendingPathComponent("Report.docx"), result = job.appendingPathComponent("Report.pdf")
        let asked = Noted<[String]>(), latch = Latch(), use = AppUse(), turn = try await use.turn(for: .pages)
        try await Osascript.$standIn.withValue({ arguments in
            asked.add(arguments)
            switch arguments.count {
            case 3:
                if how == "stopped" { await latch.pass() }
                return how.hasPrefix("not") ? how : "opened\nA"
            case 6:
                if how == "opened" { try? Data("made".utf8).write(to: result) }
                return "ok"
            default: return ""
            }
        }) {
            let work = Task {
                await IWorkAutomation.openAndExport(copy, known: "\nB", with: .pages, to: .pdf, result: result, quitting: false, removing: job, in: turn)
            }
            if how == "stopped" {
                #expect(try await eventually { asked.all.count == 1 })
                work.cancel()
            }
            let outcome = await work.value
            #expect(outcome == ["stopped": nil, "opened": "ok", "no file": "no file"][how, default: how])
            // An update, or the next file, waits until the app is in order.
            if how == "stopped" { #expect(asked.all.count == 1 && files.fileExists(atPath: job.path)) }
            await latch.open()
            turn.end()
            try await use.turn(for: .pages).end()
        }
        let first = ["imported", "A", "stay"], tidied = asked.all.filter { $0.count == 4 }.map { Array($0.dropFirst()) }
        #expect(asked.all.filter { $0.count == 6 }.map { Array($0[1...3]) } == (["opened", "no file"].contains(how) ? [first] : []))
        #expect(tidied == (how == "opened" ? [] : how.hasPrefix("not") ? [["imported", "", "stay"]] : [first]))
        #expect(files.fileExists(atPath: job.path) == (how == "opened"))
    }

    @Test func readsCSVAsNumbersWritesIt() {
        #expect(CSV.rows("a,b\r\n\"x, \"\"y\"\"\",2\r\n") == [["a", "b"], ["x, \"y\"", "2"]])
        #expect(CSV.rows("\"line\nbreak\",z\n,") == [["line\nbreak", "z"], ["", ""]])
        #expect(CSV.rows("") == [])
    }

    @Test func tidiesNumbersCSV() {
        // Numbers pads rows to the table's width and keeps its empty rows.
        let padded = "Item,Cost,,,\r\nCafé,12.5,,,\r\n\"北京, \"\"trip\"\"\",300,,,\r\n,,,,\r\n"
        let tidied = CSV.tidied(Data(padded.utf8))
        #expect(tidied.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(String(decoding: tidied.dropFirst(3), as: UTF8.self)
            == "Item,Cost\r\nCafé,12.5\r\n\"北京, \"\"trip\"\"\",300\r\n")
        // A byte-order mark already there isn't doubled.
        let marked = CSV.tidied(Data([0xEF, 0xBB, 0xBF]) + Data("a,b\n".utf8))
        #expect(String(decoding: marked.dropFirst(3), as: UTF8.self) == "a,b\r\n")
    }

    @Test func textGetsLineFeeds() {
        let data = IWorkAutomation.normalizedText(Data("Café\r北京\r\nend".utf8))
        #expect(String(decoding: data, as: UTF8.self) == "Café\n北京\nend\n")
    }
}

/// What Word, Excel and PowerPoint are sent, as text, and which documents are chosen: that part is
/// run, with a list standing in for the app. Nothing is sent to any app.
struct OfficeScriptTests {
    static let scripts = [("document", WordAutomation.script, "docx"), ("workbook", ExcelAutomation.script, "xlsx"),
                          ("presentation", PowerPointAutomation.script, "pptx")]

    static let folder = "/Users/someone/Library/Caches/com.yihao.YihaosNotch/App"

    /// What's open: its name and where it is, as the app would say it.
    struct Open: Hashable {
        let name: String, place: String
        init(_ name: String, in folder: String = OfficeScriptTests.folder) { (self.name, place) = (name, folder + "/" + name) }
        /// Never saved, or somewhere the app doesn't say.
        init(unsaved name: String) { (self.name, place) = (name, name) }
        /// As older ones say it.
        init(colons name: String) {
            (self.name, place) = (name, "Macintosh HD" + (OfficeScriptTests.folder + "/" + name).replacingOccurrences(of: "/", with: ":"))
        }
    }

    /// What becomes of what's open: which the script would save from, given only the copy, which it
    /// closes, given all of `files`, and whether the app quits then, when asked to.
    struct Outcome: Equatable {
        var saved: [String], left: [String], quits: Bool
    }

    /// Runs the choosing itself for each list, in one go, with these handlers in place of the app's.
    private func outcomes(_ lists: [[Open]], source: String, files: String) async throws -> [Outcome] {
        func list(_ texts: [String]) -> String { "{" + texts.map { "\"\($0)\"" }.joined(separator: ", ") + "}" }
        let script = OfficeScript.choosing + """

            property names : {}
            property places : {}
            property didQuit : false

            on isRunning()
                return true
            end isRunning

            on openNames()
                return names
            end openNames

            on whereIs(theName)
                repeat with i from 1 to count of names
                    if item i of names is theName then return i
                end repeat
                error "no such document" number -1728
            end whereIs

            on placeOf(theName)
                return item (my whereIs(theName)) of places
            end placeOf

            on closeOurs(theName)
                set gone to my whereIs(theName)
                set {newNames, newPlaces} to {{}, {}}
                repeat with i from 1 to count of names
                    if i is not gone then
                        set end of newNames to item i of names
                        set end of newPlaces to item i of places
                    end if
                end repeat
                set {names, places} to {newNames, newPlaces}
            end closeOurs

            on quitIfEmpty()
                if (count of names) is 0 then set didQuit to true
            end quitIfEmpty

            on outcome(someNames, somePlaces, argv)
                set {names, places, didQuit} to {someNames, somePlaces, false}
                set saved to my ourNames(item 1 of argv)
                my tidy(item 2 of argv, "quit")
                set AppleScript's text item delimiters to "/"
                return (saved as text) & "|" & (names as text) & "|" & didQuit
            end outcome

            on run argv
                set found to {}
            \(lists.map { "    set end of found to my outcome(\(list($0.map(\.name))), \(list($0.map(\.place))), argv)" }.joined(separator: "\n"))
                set AppleScript's text item delimiters to linefeed
                return found as text
            end run
            """
        let output = try #require(await Osascript.run(script, arguments: [source, files], deadline: 60))
        return output.components(separatedBy: "\n").map { line in
            let parts = line.components(separatedBy: "|").map { $0.components(separatedBy: "/").filter { !$0.isEmpty } }
            return Outcome(saved: parts[0], left: parts[1], quits: parts[2] == ["true"])
        }
    }

    /// Only the very files of the conversion, whatever else has its id in the name and in
    /// whichever order they're open.
    @Test(arguments: ["docx", "xlsx", "pptx"]) func onlyItsOwnFilesAreChosen(ext: String) async throws {
        let id = UUID().uuidString
        let input = "\(id).\(ext)", output = "\(id)-out.\(ext)"
        let files = [input, output].map { Self.folder + "/" + $0 }
        let budget = Open("Budget.\(ext)", in: "/Users/someone/Documents"), new = Open(unsaved: "Document1")
        // What somebody can make of the copy.
        let theirs = [Open(unsaved: "\(id) copy.\(ext)"), Open("\(id) copy.\(ext)"), Open("Budget \(input)"), Open("\(id).\(ext)x"),
                      Open("\(id)-out 2.\(ext)"), Open(unsaved: "\(id)1"), Open("\(id).pdf"), Open(id)]
        let cases: [(open: [Open], saved: [String], closed: [String])] = [
            ([], [], []),
            ([budget, new], [], []),
            ([Open(input)], [input], [input]),
            ([Open(output)], [], [output]),
            ([Open(colons: input), budget], [input], [input]),
            ([budget, Open(input), new], [input], [input]),
            ([Open(input), Open(output), budget], [input], [input, output]),
            (theirs, [], []),
            (theirs + [Open(input), Open(output), budget], [input], [input, output]),
            // Its name, but somewhere else, or nowhere yet.
            ([Open(input, in: "/Users/someone/Desktop"), Open(output, in: "/Users/someone/Desktop")], [], []),
            ([Open(unsaved: input)], [], []),
            // Two of that name: which one the app would take isn't known.
            ([Open(input), Open(input, in: "/Users/someone/Desktop"), Open(output)], [], [output]),
        ]
        var lists: [[Open]] = [], expected: [Outcome] = []
        for (open, saved, closed) in cases {
            for order in [open, open.reversed(), Array(open.dropFirst(open.count / 2) + open.prefix(open.count / 2))] {
                lists.append(order)
                let left = order.map(\.name).filter { !closed.contains($0) }
                expected.append(Outcome(saved: saved, left: left, quits: left.isEmpty))
            }
        }
        let found = try await outcomes(lists, source: files[0], files: files.joined(separator: "\n"))
        #expect(found.count == lists.count)
        for (index, outcome) in found.enumerated() {
            #expect(outcome == expected[index], "\(lists[index].map(\.place))")
        }
    }

    /// Stopped after the app was asked for the copy, and before it opened it: that's waited for, and
    /// closed. The app quits only after that.
    @Test func whatOpensLateIsClosedToo() async throws {
        let file = Self.folder + "/a.docx"
        let script = OfficeScript.choosing + """

            property looks : 0
            property done : {}

            on isRunning()
                return true
            end isRunning

            on openNames()
                set looks to looks + 1
                if looks is 1 or done is not {} then return {"mine.docx"}
                return {"mine.docx", "a.docx"}
            end openNames

            on placeOf(theName)
                return "\(Self.folder)/" & theName
            end placeOf

            on closeOurs(theName)
                set end of done to "closed " & theName
            end closeOurs

            on quitIfEmpty()
                set end of done to "asked to quit"
            end quitIfEmpty

            on run argv
                my tidyLater(item 1 of argv, "quit")
                set AppleScript's text item delimiters to ", "
                return done as text
            end run
            """
        #expect(await Osascript.run(script, arguments: [file], deadline: 60) == "closed a.docx, asked to quit")
    }

    /// The app may say where a file is without the links that lead there.
    @Test func aLinkOnTheWayIsNoOtherPlace() async throws {
        let own = OwnFolder("Office"), real = own.url.appendingPathComponent("real"), link = own.url.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let source = link.appendingPathComponent("a.docx"), result = link.appendingPathComponent("a-out.docx")
        let arguments = OfficeScript.arguments(source: source, result: result, wasRunning: true)
        #expect(arguments.count == 3 && arguments[2] == "stay")
        let path = try #require(realpath(real.path, nil).map { String(cString: $0) })
        let lists = [link.path, path, own.url.path].map { [Open("a.docx", in: $0), Open("a-out.docx", in: $0)] }
        let found = try await outcomes(lists, source: arguments[0], files: arguments[1])
        let ours = Outcome(saved: ["a.docx"], left: [], quits: true)
        #expect(found == [ours, ours, Outcome(saved: [], left: ["a.docx", "a-out.docx"], quits: false)])
    }

    /// A place in the list is another document's once something opens or comes to the front.
    /// Asked for by its place, that one was closed without saving.
    @Test(arguments: scripts) func nothingIsAskedForByItsPlace(kind: String, script: String, _: String) throws {
        let mentions = try NSRegularExpression(pattern: "\\b\(kind) (theName|\\(item 1 of ourList as text\\)|\\S+)")
        var found: Set<String> = []
        for match in mentions.matches(in: script, range: NSRange(script.startIndex..., in: script)) {
            found.insert(String(script[Range(match.range(at: 1), in: script)!]))
        }
        // Beside the two: "open workbook workbook file name", "save workbook as", "format document default".
        #expect(found.contains("(item 1 of ourList as text)"))
        #expect(found.subtracting(["theName)", "theName", "(item 1 of ourList as text)", "file", "normal", "as", "default", "workbook"]) == [])
        for word in ["front \(kind)", "active \(kind)", "last \(kind)", "first \(kind)", "\(kind)s whose", "item i of"] {
            #expect(!script.contains(word))
        }
        #expect(script.components(separatedBy: "close \(kind) theName saving no").count == 2)
        #expect(script.components(separatedBy: "saving no").count == 2)
    }

    /// Only the copy is saved from, and only that and what it's saved as are closed.
    @Test(arguments: scripts) func eachIsGivenItsOwnFiles(kind: String, script: String, _: String) throws {
        let run = try #require(script.components(separatedBy: "on run argv\n").last)
        #expect(run.components(separatedBy: "my ourNames(").count == 2)
        #expect(run.contains("set ourList to my ourNames(item -3 of argv)\n"))
        #expect(run.contains("set the\(["document": "Doc", "workbook": "Book", "presentation": "Pres"][kind]!) to \(kind) (item 1 of ourList as text)\n"))
        #expect(run.components(separatedBy: "my tidy(").count == 2)
        #expect(run.contains("my tidy(item -2 of argv, item -1 of argv)\n"))
        #expect(!script.contains("theId"))
    }

    /// Stopped, or quit by somebody meanwhile: the clean-up doesn't start the app again. And it
    /// quits only with nothing open, without throwing away what may have just opened: not even a
    /// Personal Macro Workbook.
    @Test(arguments: scripts) func theCleanUpIsCareful(kind: String, script: String, _: String) throws {
        let tidy = try #require(script.components(separatedBy: "on tidy(theFiles, quitting)\n").last)
        #expect(tidy.trimmingCharacters(in: .whitespaces).hasPrefix("if not my isRunning() then return\n"))
        #expect(script.contains("on isRunning()\n    return application id \"com.microsoft."))
        #expect(tidy.contains(#"if quitting is "quit" then my quitIfEmpty()"#))
        #expect(script.contains("if (count of \(kind)s) is 0 then quit\n"))
        #expect(!script.contains("quit saving") && !script.contains("PERSONAL"))
    }
}

/// Excel, which has somebody allow each file and folder it's only told the path of, and crashes when a
/// workbook is closed while it's still saving it.
struct ExcelTests {
    /// It's handed the folder, then the copy, before it's told a path.
    @Test func isHandedWhatItWorksOn() throws {
        let run = try #require(ExcelAutomation.script.components(separatedBy: "on run argv\n").last)
        #expect(run.contains("set inFile to (POSIX file inPath) as alias\n"))
        #expect(run.contains("set outFolder to (POSIX file (item 5 of argv)) as alias\n"))
        let opened = run.components(separatedBy: "open workbook workbook file name ").dropFirst().map { $0.prefix { !$0.isWhitespace } }
        #expect(opened == ["outFolder", "inFile", "inPath", "inText"])
        // Asked about nothing that's in it, and nothing's changed in it.
        #expect(run.components(separatedBy: " update links do not update links read only true\n").count == 4)
    }

    /// Nothing is saved for a conversion that was stopped while Excel was still opening the copy.
    @Test func aStopIsSeenBeforeSaving() async throws {
        let own = OwnFolder("Excel")
        let run = try #require(ExcelAutomation.script.components(separatedBy: "on run argv\n").last)
        let look = try #require(run.range(of: "if my wasStopped(item 5 of argv) then error \"stopped\"\n"))
        #expect(try look.upperBound < #require(run.range(of: "save workbook as")).lowerBound)
        // The handler itself, without any app.
        let script = try #require(ExcelAutomation.script.components(separatedBy: "on run argv\n").first?.components(separatedBy: "on wasStopped").last)
        let source = "on wasStopped" + script + "\non run argv\n    return my wasStopped(item 1 of argv)\nend run"
        #expect(await Osascript.run(source, arguments: [own.url.path], deadline: 60) == "false")
        try Data().write(to: own.url.appendingPathComponent(ExcelAutomation.stopNote))
        #expect(await Osascript.run(source, arguments: [own.url.path], deadline: 60) == "true")
    }

    /// The script itself, with only what it asks of Excel replaced: `saves` is what happens at each save.
    private func runScript(_ saves: String...) async throws -> (said: String?, did: [String]) {
        let own = OwnFolder("Excel"), log = own.url.appendingPathComponent("log"), copy = own.url.appendingPathComponent("a.csv")
        for file in [log, copy] { try Data().write(to: file) }
        var body = try #require(ExcelAutomation.script.components(separatedBy: "on wasStopped").last)
        for (what, instead) in [
            (#"tell application id "[^"]*""#, "tell me"),
            (#"open workbook workbook file name .*"#, "my noteDown(\"open\")"),
            (#"save workbook as theBook filename (\w+) .*"#, "my fakeSave()"),
            (#"set theBook to .*"#, "set theBook to 1"),
            (#"set fileType to .*"#, "set fileType to 1"),
        ] {
            #expect(body.range(of: what, options: .regularExpression) != nil)
            body = body.replacingOccurrences(of: what, with: instead, options: .regularExpression)
        }
        let cases = saves.enumerated().map { "if saves is \($0 + 1) then\n\($1)\nend if" }.joined(separator: "\n")
        let source = """
            property saves : 0
            on noteDown(what)
                do shell script "echo " & what & " >> " & quoted form of "\(log.path)"
            end noteDown
            on stopNow()
                do shell script "touch " & quoted form of "\(own.url.path)/\(ExcelAutomation.stopNote)"
            end stopNow
            on fakeSave()
                set saves to saves + 1
                my noteDown("save")
                \(cases)
            end fakeSave
            on ourNames(theFiles)
                return {"a.csv"}
            end ourNames
            on tidy(theFiles, quitting)
                my noteDown("close")
            end tidy

            """ + "on wasStopped" + body
        let said = await Osascript.run(source, arguments: [copy.path, "/out.pdf", "pdf", "back", own.url.path, copy.path, "keep"], deadline: 60)
        let did = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        return (said, did.filter { $0 != "open" })
    }

    /// It says how it ended only once Excel has answered and the workbook is closed. If Excel's answer
    /// is lost, it doesn't try again and closes nothing.
    @Test func saysWhetherExcelIsDone() async throws {
        var end = try await runScript("")
        #expect(end.said == "ok" && end.did == ["save", "close"])
        end = try await runScript("error \"no\" number -50", "")
        #expect(end.said == "ok" && end.did == ["save", "save", "close"])
        end = try await runScript("error \"no\" number -50", "error \"no\" number -50")
        #expect(end.said == "failed" && end.did == ["save", "save", "close"])
        for lost in [-600, -609, -1711, -1712, -1718] {
            end = try await runScript("error \"gone\" number \(lost)", "")
            #expect(end.said == "lost" && end.did == ["save"], "\(lost)")
        }
        end = try await runScript("error \"no\" number -50", "error \"gone\" number -609")
        #expect(end.said == "lost" && end.did == ["save", "save"])
    }

    /// A Stop while Excel fails to save: there's no second attempt.
    @Test func aStopIsSeenBeforeSavingAgain() async throws {
        let end = try await runScript("my stopNow()\nerror \"no\" number -50", "")
        #expect(end.said == "failed" && end.did == ["save", "close"])
    }

    /// Stands in for Excel, busy saving until `saved` opens, and for the script, which goes on until
    /// `ended` opens: it may be gone before Excel is done.
    private final class FakeExcel: Sendable {
        let saved = Latch(), ended = Latch()
        let says: String?
        private let events = Mutex<[String]>([])
        var all: [String] { events.withLock { $0 } }

        init(says: String?) { self.says = says }

        @Sendable func run(_ arguments: [String]) async -> String? {
            guard arguments.count > 2 else {
                events.withLock { $0.append("asked to close") }
                return ""
            }
            events.withLock { $0.append("saving") }
            Task {
                await saved.pass()
                events.withLock { $0.append(FileManager.default.fileExists(atPath: arguments[4] + "/" + ExcelAutomation.stopNote) ? "saved, told of the stop" : "saved") }
            }
            await ended.pass()
            return says
        }
    }

    enum Wait: CaseIterable { case none, stopped, tooLong }

    /// Converts with `excel`, up to where the person gets on: at once after a Stop, or once they've
    /// waited long enough, or else when the script ends. Then `rest` gets the files that are left.
    private func convert(_ excel: FakeExcel, _ wait: Wait, rest: (AppUse, () -> Int) async throws -> Void) async throws {
        let own = OwnFolder("Excel"), use = AppUse()
        let input = own.url.appendingPathComponent("a.csv"), out = own.url.appendingPathComponent("a.pdf")
        let work = own.url.appendingPathComponent("Excel")
        try Data("1,2".utf8).write(to: input)
        func files() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: work.path))?.count ?? 0 }
        try await ConvertApp.$foldersForTesting.withValue(own.url) {
            try await AppUse.$current.withValue(use) {
                try await Osascript.$standIn.withValue(excel.run) {
                    let conversion = Task {
                        try await ExcelAutomation.convert(input, csv: nil, to: .pdf, out: out, patience: wait == .tooLong ? 0.05 : 290)
                    }
                    while excel.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
                    #expect(files() == 2)
                    switch wait {
                    case .none:
                        await excel.ended.open()
                        await #expect(throws: ConvertError.self) { try await conversion.value }
                    case .stopped:
                        conversion.cancel()
                        await #expect(throws: CancellationError.self) { try await conversion.value }
                    case .tooLong:
                        await #expect(throws: ConvertError.self) { try await conversion.value }
                    }
                    try await rest(use, files)
                    #expect(!FileManager.default.fileExists(atPath: out.path))
                }
            }
        }
    }

    /// The script is gone (nil: it crashed, or ran out of time) or can't tell, while Excel is saving:
    /// nothing is closed or removed, also not later, and the next conversion gets its turn.
    @Test(.timeLimit(.minutes(2)), arguments: Wait.allCases, [nil, "lost", "", "something else"] as [String?])
    func aLostScriptLeavesTheWorkbook(_ wait: Wait, _ says: String?) async throws {
        let excel = FakeExcel(says: says)
        try await convert(excel, wait) { use, files in
            await excel.ended.open()
            let next = try await use.turn(for: .excel)
            #expect(excel.all == ["saving"] && files() == 2)
            await excel.saved.open()
            while excel.all.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
            next.end()
            try await use.turn(for: .excel).end()
            #expect(excel.all.count == 2 && excel.all[1].hasPrefix("saved") && files() == 2)
        }
    }

    /// After a Stop, or once they've waited long enough, the person gets on at once. The files go only
    /// when the script says Excel is done and the workbook closed, which isn't asked for again, and
    /// only then is it the next one's turn.
    @Test(.timeLimit(.minutes(2)), arguments: [Wait.stopped, .tooLong], ["ok", "failed"])
    func aStopWaitsForExcel(_ wait: Wait, _ says: String) async throws {
        let excel = FakeExcel(says: says)
        try await convert(excel, wait) { use, files in
            try await Task.sleep(for: .milliseconds(200))
            #expect(excel.all == ["saving"] && files() == 2)
            await excel.saved.open()
            while excel.all.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(files() == 2)
            await excel.ended.open()
            try await use.turn(for: .excel).end()
            #expect(excel.all == ["saving", "saved, told of the stop"] && files() == 0)
        }
    }

    /// The script says it's done, but there's no file, or that it failed: so did the conversion.
    @Test(.timeLimit(.minutes(2)), arguments: ["ok", "failed"]) func noFileIsAFailure(_ says: String) async throws {
        let excel = FakeExcel(says: says)
        await excel.saved.open()
        try await convert(excel, .none) { use, files in
            try await use.turn(for: .excel).end()
            #expect(files() == 0 && !excel.all.contains("asked to close"))
        }
    }

    /// Somebody who waited long enough is told so, while the work goes on.
    @Test func patienceEnds() async {
        let latch = Latch()
        let work = Task<String?, Never> {
            await latch.pass()
            return "ok"
        }
        #expect(await ConvertApp.unlessStopped(work, within: 0.05) == nil)
        await latch.open()
        #expect(await ConvertApp.unlessStopped(work, within: 60) == "ok")
        #expect(await ConvertApp.unlessStopped(work) == "ok")
    }
}

/// The AppleScript sent to Microsoft Word, as text: nothing is run.
struct WordScriptTests {
    @Test func findsTheCopyByNameAndAlwaysClosesIt() {
        let script = WordAutomation.script
        // Word's `open` returns nothing: a variable set to it is undefined.
        #expect(!script.contains("to open inFile"))
        #expect(script.contains("open inFile read only true"))
        // Closed whether or not the save worked, then the error is passed on.
        #expect(script.contains("my tidy(item -2 of argv, item -1 of argv)"))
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
