import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// The AppleScript sent to Keynote, Numbers and Pages, as text, and which documents are chosen: that
/// part is run, with a list standing in for the app. Nothing is sent to any app.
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
        #expect(script.contains("saving no"))
        #expect(!script.contains("save theDoc"))
        #expect(script.contains("if (count of documents) is 0 then quit\n"))
        #expect(!script.contains("quit saving"))
        // What it exported is still the only one it can be, or it isn't handed on.
        #expect(script.contains(#"if my ourDocs(ourPlaces, knownIds, copyNames) is not found then error "not sure""#))
        // Never by its place, which is another's once something opens.
        for word in ["document i", "document 1", "front document", "last document", "active document"] { #expect(!script.contains(word)) }
        #expect(script.components(separatedBy: "first document").count == script.components(separatedBy: "first document whose id is ").count)
        // macOS refusing to let the notch control the app is told apart.
        #expect(script.contains("-1743"))
        #expect(IWorkAutomation.readyScript(bundleID: "com.apple.Pages", launching: true)
            .contains(#"if errorNumber is -1743 then return "denied""#))
        // The clean-up takes the arguments the conversion passes after the format.
        let arguments = IWorkAutomation.arguments(copy: URL(fileURLWithPath: "/nowhere/A plan.docx"), known: "\nA\nB", quitting: true)
        #expect(arguments == ["/nowhere/A plan.docx", "\nA\nB", "A plan\nA plan.docx", "quit"])
        for name in ["tidy", "tidyLater"] {
            #expect(IWorkAutomation.tidyHandler(bundleID: "com.apple.Pages").contains("on \(name)(ourPlaces, knownIds, copyNames, quitting)"))
        }
        #expect(script.contains("my tidy(ourPlaces, knownIds, copyNames, item 6 of argv)"))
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
    func laterScriptsNeverLaunchTheApp(app: ConvertApp) {
        let id = app.bundleIDs[0]
        let guardLine = #"if not (application id "\#(id)" is running) then return"#
        let scripts = [IWorkAutomation.tidyHandler(bundleID: id),
                       IWorkAutomation.script(for: app, bundleID: id),
                       IWorkAutomation.readyScript(bundleID: id, launching: false)]
        for script in scripts {
            #expect(!script.contains("to launch"))
            let asking: Set = ["isRunning", "openIds", "placeOf", "nameOf", "closeOurs", "quitIfEmpty"]
            let all = handlers(in: script), talking = all.filter { !asking.contains($0.name) && $0.body.contains("application id") }
            for tidy in all where tidy.name == "tidy" { #expect(tidy.body.hasPrefix("if not my isRunning() then return\n")) }
            for later in all where later.name == "tidyLater" {
                #expect(later.body.hasPrefix("repeat 5 times\nif not my isRunning() then return\n"))
            }
            #expect(!talking.isEmpty || all.contains { $0.name == "tidy" })
            for handler in talking {
                let check = handler.body.range(of: guardLine)
                let tell = handler.body.range(of: #"tell application id "\#(id)""#)
                #expect(check != nil, "\(handler.name) has no is-running check")
                if let check, let tell { #expect(check.lowerBound < tell.lowerBound, "\(handler.name)") }
            }
        }
        #expect(IWorkAutomation.tidyHandler(bundleID: id).contains("on isRunning()\n    return application id \"\(id)\" is running\n"))
        // The ready script checks again on every try, not just at the start.
        let waiting = IWorkAutomation.readyScript(bundleID: id, launching: false)
        #expect(waiting.components(separatedBy: guardLine).count - 1 == 2)
        // Only a conversion that didn't launch the app itself asks the script to.
        #expect(IWorkAutomation.readyScript(bundleID: id, launching: true)
            .contains(#"tell application id "\#(id)" to launch"#))
    }

    private static let place = "/Users/someone/Library/Caches/com.yihao.YihaosNotch/Pages/ID/Report"

    /// What's open: its id, what it's called and where it is; nil for one that has no place yet, and
    /// "gone" for one that's closed while it's asked about.
    struct Open {
        let id: String, name: String, place: String?
        init(_ id: String, _ name: String, _ place: String? = nil) { (self.id, self.name, self.place) = (id, name, place) }
    }

    /// What's open and what was before, and what the copy is called while it has no place. The
    /// documents of `later` open after two looks.
    struct Case {
        var open: [Open], known: [String] = [], later: [Open] = [], names = ["Report", "Report.docx"]
    }

    /// Runs the choosing itself for each case, in one go, with these handlers in place of the app's:
    /// the order is another each time anything is asked. Tells what's chosen, and what's closed.
    private func outcomes(_ cases: [Case], place: String, tidy: String) async throws -> [String] {
        func list(_ texts: [String]) -> String { "{" + texts.map { "\"\($0)\"" }.joined(separator: ", ") + "}" }
        func lines(_ texts: [String]) -> String { texts.isEmpty ? "\"\"" : texts.map { "\"\($0)\"" }.joined(separator: " & linefeed & ") }
        func lists(_ open: [Open]) -> String { "{\(list(open.map(\.id))), \(list(open.map(\.name))), \(list(open.map { $0.place ?? "" }))}" }
        // Without the waiting itself.
        let script = IWorkAutomation.choosing.replacingOccurrences(of: "delay 1\n", with: "delay 0.01\n") + """

            property ids : {}
            property titles : {}
            property placesOf : {}
            property looks : 0
            property coming : {}
            property done : {}

            on turn()
                if (count of ids) < 2 then return
                set {ids, titles, placesOf} to {rest of ids & item 1 of ids, rest of titles & item 1 of titles, rest of placesOf & item 1 of placesOf}
            end turn

            on whereIs(docId)
                my turn()
                repeat with i from 1 to count of ids
                    if item i of ids is docId then return i
                end repeat
                error "no such document" number -1728
            end whereIs

            on isRunning()
                return true
            end isRunning

            on openIds()
                set looks to looks + 1
                if looks is 3 then
                    set {moreIds, moreTitles, morePlaces} to coming
                    set {ids, titles, placesOf} to {ids & moreIds, titles & moreTitles, placesOf & morePlaces}
                end if
                my turn()
                return ids
            end openIds

            on placeOf(docId)
                set n to my whereIs(docId)
                set thePlace to item n of placesOf
                if thePlace is "gone" then error "no such document" number -1728
                return thePlace
            end placeOf

            on nameOf(docId)
                set n to my whereIs(docId)
                return item n of titles
            end nameOf

            on closeOurs(docId)
                set gone to my whereIs(docId)
                set {newIds, newTitles, newPlaces} to {{}, {}, {}}
                repeat with i from 1 to count of ids
                    if i is not gone then
                        set end of newIds to item i of ids
                        set end of newTitles to item i of titles
                        set end of newPlaces to item i of placesOf
                    end if
                end repeat
                set {ids, titles, placesOf} to {newIds, newTitles, newPlaces}
                set end of done to docId
            end closeOurs

            on quitIfEmpty()
                if (count of ids) is 0 then set end of done to "quit"
            end quitIfEmpty

            on outcome(someDocs, laterDocs, known, names)
                set {ids, titles, placesOf} to someDocs
                set {coming, looks, done} to {laterDocs, 0, {}}
                set chosen to {}
                if laterDocs is {{}, {}, {}} then set chosen to my ourDocs("\(place)", known, names)
                my \(tidy)("\(place)", known, names, "quit")
                set AppleScript's text item delimiters to " "
                return (chosen as text) & "|" & (done as text)
            end outcome

            on run argv
                set found to {}
            \(cases.map { "    set end of found to my outcome(\(lists($0.open)), \(lists($0.later)), \(lines($0.known)), \(lines($0.names)))" }.joined(separator: "\n"))
                set AppleScript's text item delimiters to linefeed
                return found as text
            end run
            """
        return try #require(await Osascript.run(script, deadline: 60)).components(separatedBy: "\n")
    }

    /// Only the copy, in whichever order they're open, and whatever comes to the front between two
    /// questions.
    @Test func onlyItsOwnDocumentIsChosen() async throws {
        let place = Self.place + ".pages", mine = "/Users/someone/Documents/Report.pages", import1 = Open("I1", "Report"), import2 = Open("I2", "Report.docx")
        let ours = Open("A", "Report", place), theirs = Open("T", "Report", mine), other = Open("O", "Budget", "/Users/someone/Budget.pages")
        let new = Open("N", "Untitled")
        let expected: [(open: [Open], known: [String], ours: String)] = [
            ([], [], ""),
            ([theirs, other, new], [], ""),
            ([ours], [], "A"),
            ([theirs, ours, other, new], ["O"], "A"),
            // A document that's a folder.
            ([Open("A", "Report", place + "/"), theirs], [], "A"),
            // Somebody's own copies of it, also in the same folder, and in a folder of the same name.
            ([Open("B", "Report copy", place.replacingOccurrences(of: ".pages", with: " copy.pages")), Open("C", "Report", place + "/Report.pages"),
              Open("D", "Report", "/Volumes/Disk" + place), Open("E", "report", place.replacingOccurrences(of: "Report", with: "report"))], [], ""),
            // Imported: no place yet.
            ([import1, theirs, new], [], "I1"),
            ([import2, Open("J", "report"), Open("K", "Report copy")], [], "I2"),
            // Numbered, as there's a Report already: open, or only saved in iCloud.
            ([Open("I2", "Report 2"), theirs], ["T"], "I2"),
            ([Open("I2", "Report 12")], [], "I2"),
            ([Open("I2", "Report 2"), import1], ["I1"], "I2"),
            ([Open("I2", "Report 2"), import1], [], ""),
            ([Open("B", "Report 2b"), Open("C", "Report "), Open("D", "Report2"), Open("E", "report 2"), Open("F", "My Report 2"),
              Open("G", "Report 2 2"), Open("H", "Report -2")], [], ""),
            // Open before, so it's somebody's; the new one isn't.
            ([import1, import2], ["I1"], "I2"),
            ([ours], ["A"], ""),
            // A known id is another's, though this one's is part of it.
            ([ours], ["AB", "BA"], "A"),
            // Two new ones of that name: one is somebody's, and nothing says which.
            ([import1, import2], [], ""),
            ([import1, Open("I3", "Report"), import2, other], [], ""),
            // Where it is says more than what it's called.
            ([ours, import1], [], "A"),
            // Closed while it's asked about: the other stays the only one.
            ([Open("I1", "Report", "gone"), import2], [], "I2"),
            // Two with one id: it would be anybody's guess which is closed.
            ([ours, Open("A", "Report", mine)], [], ""),
        ]
        var cases: [Case] = [], results: [String] = []
        for (open, known, ours) in expected {
            for order in [open, open.reversed(), Array(open.dropFirst(1) + open.prefix(1))] {
                cases.append(Case(open: order, known: known))
                let quits = order.allSatisfy { $0.id == ours } && (order.count < 2)
                results.append("\(ours)|" + [ours, quits ? "quit" : ""].filter { !$0.isEmpty }.joined(separator: " "))
            }
        }
        let found = try await outcomes(cases, place: place, tidy: "tidy")
        #expect(found.count == cases.count)
        for (index, outcome) in found.enumerated() { #expect(outcome == results[index], "\(cases[index])") }
    }

    /// After a stop, the copy may open late, and somebody's own import of the original first.
    @Test func whatOpensLateIsWaitedFor() async throws {
        let place = Self.place + ".docx", ours = Open("I1", "Report"), theirs = Open("I2", "Report")
        let found = try await outcomes([
            Case(open: [], later: [Open("A", "Report", place)]),
            Case(open: [], later: [ours]),
            Case(open: [theirs], later: [ours]),
            // The copy wasn't opened at all: then one without a place is somebody's.
            Case(open: [theirs], later: [Open("N", "Untitled")], names: []),
        ], place: place, tidy: "tidyLater")
        #expect(found == ["|A quit", "|I1 quit", "|", "|"])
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
