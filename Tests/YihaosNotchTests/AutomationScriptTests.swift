import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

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

/// What Word, Excel and PowerPoint are sent, as text: nothing is run.
struct OfficeScriptTests {
    static let scripts = [("document", WordAutomation.script), ("workbook", ExcelAutomation.script),
                          ("presentation", PowerPointAutomation.script)]

    /// A place in the list is another document's once something opens or comes to the front.
    /// Asked for by its place, that one was closed without saving.
    @Test(arguments: scripts) func nothingIsAskedForByItsPlace(kind: String, script: String) throws {
        let mentions = try NSRegularExpression(pattern: "\\b\(kind) (\\(ourName as text\\)|\\(item 1 of ourList as text\\)|\\S+)")
        var found: Set<String> = []
        for match in mentions.matches(in: script, range: NSRange(script.startIndex..., in: script)) {
            found.insert(String(script[Range(match.range(at: 1), in: script)!]))
        }
        // Beside the two: "open workbook workbook file name", "save workbook as", "format document default".
        #expect(found.contains("(ourName as text)") && found.contains("(item 1 of ourList as text)"))
        #expect(found.subtracting(["(ourName as text)", "(item 1 of ourList as text)", "file", "normal", "as", "default", "workbook"]) == [])
        for word in ["front \(kind)", "active \(kind)", "last \(kind)", "first \(kind)", "\(kind)s whose", "item i of"] {
            #expect(!script.contains(word))
        }
        #expect(script.components(separatedBy: "saving no").count == 2)
    }

    /// Stopped, or quit by somebody meanwhile: the clean-up doesn't start the app again. And it
    /// quits only with nothing open, without throwing away what may have just opened.
    @Test(arguments: scripts) func theCleanUpIsCareful(kind: String, script: String) throws {
        let tidy = try #require(script.components(separatedBy: "on tidy(theId, quitting)\n").last)
        #expect(tidy.trimmingCharacters(in: .whitespaces).hasPrefix("if not (application id \"com.microsoft."))
        #expect(script.contains("if quitting is \"quit\" and (count of \(kind)s) is 0 then quit\n"))
        #expect(!script.contains("quit saving"))
    }
}

/// Excel's clean-up, as text: nothing is run (tests never send Apple events).
struct ExcelScriptTests {
    @Test func closesOnlyItsOwnWorkbooksAndNeverDiscardsOthers() {
        let script = ExcelAutomation.tidyHandler
        // Its own: the conversion's id is in the name of its copy and of what it saved.
        #expect(script.contains("if (openName as text) contains theId then"))
        #expect(script.contains("close workbook (ourName as text) saving no"))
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
        // Closed whether or not the save worked, then the error is passed on.
        #expect(script.contains("my tidy(theId, item 5 of argv)"))
        #expect(script.contains("close document (ourName as text) saving no"))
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
