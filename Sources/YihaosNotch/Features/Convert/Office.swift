import AppKit
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// What the AppleScript sent to Word, PowerPoint and Excel has in common.
enum OfficeScript {
    /// `ourNames` lists which of a conversion's own files are open: the copy it was given, and what
    /// that is once it's been saved. Each by its whole name, with only one open of that name, and
    /// from the very place it was put in. Anything else is somebody's, also what they made of the
    /// copy: a duplicate has the conversion's id in its name too.
    ///
    /// `tidy` closes those without saving, then quits if asked (the app was started for this) and
    /// nothing at all is left: anything else, even a hidden Personal Macro Workbook, may hold
    /// unsaved work. A plain `quit` has nothing to discard then, and asks about whatever opened in
    /// the meantime.
    ///
    /// `tidyLater` is for after a Stop: the app may have been asked for the copy and open it only
    /// now, so it's waited for a few seconds first.
    ///
    /// Asks the app only through `asking`, so that tests can stand in for it.
    static let choosing = """
        on ourNames(theFiles)
            set ourList to {}
            repeat with oneFile in paragraphs of theFiles
                set wantedPath to oneFile as text
                set AppleScript's text item delimiters to "/"
                set wantedName to last text item of wantedPath
                set AppleScript's text item delimiters to ""
                set seen to 0
                repeat with openName in my openNames()
                    if (openName as text) is wantedName then set seen to seen + 1
                end repeat
                if seen is 1 and ourList does not contain wantedName then
                    -- Not known yet, or gone since: not ours for now.
                    set openPath to ""
                    try
                        set openPath to my placeOf(wantedName)
                    end try
                    if openPath contains ":" and openPath does not start with "/" then set openPath to POSIX path of openPath
                    if openPath is wantedPath then set end of ourList to wantedName
                end if
            end repeat
            return ourList
        end ourNames

        on tidy(theFiles, quitting)
            if not my isRunning() then return
            try
                repeat with ourName in my ourNames(theFiles)
                    try
                        my closeOurs(ourName as text)
                    end try
                end repeat
            end try
            try
                if quitting is "quit" then my quitIfEmpty()
            end try
        end tidy

        on tidyLater(theFiles, quitting)
            repeat 5 times
                if not my isRunning() then return
                if my ourNames(theFiles) is not {} then exit repeat
                delay 1
            end repeat
            my tidy(theFiles, quitting)
        end tidyLater
        """

    /// Each document is asked for by its whole name, which the app looks up as it does what it's
    /// asked. Never by its place in the list: that's another's as soon as something opens or comes
    /// to the front. If the name is gone, nothing happens. `kind` is what the app calls a document.
    ///
    /// `isRunning` sends nothing: anything sent to an app that isn't running would start it again.
    private static func asking(bundleID: String, kind: String) -> String {
        """
        on isRunning()
            return application id "\(bundleID)" is running
        end isRunning

        on openNames()
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    return (name of every \(kind)) as list
                end timeout
            end tell
        end openNames

        on placeOf(theName)
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    return (full name of \(kind) theName) as text
                end timeout
            end tell
        end placeOf

        on closeOurs(theName)
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    close \(kind) theName saving no
                end timeout
            end tell
        end closeOurs

        on quitIfEmpty()
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    if (count of \(kind)s) is 0 then quit
                end timeout
            end tell
        end quitIfEmpty
        """
    }

    static func tidyHandler(bundleID: String, kind: String) -> String {
        choosing + "\n\n" + asking(bundleID: bundleID, kind: kind)
    }

    /// What each script ends with: the copy to save, all that may be closed, and whether to quit.
    /// The clean-up afterwards takes the last two.
    static func arguments(source: URL, result: URL, wasRunning: Bool) -> [String] {
        [list([source]), list([source, result]), wasRunning ? "stay" : "quit"]
    }

    /// `files` as the handlers take them, a line each. Also as they are without links on the way,
    /// as an app may say where they are.
    static func list(_ files: [URL]) -> String {
        files.flatMap { file in
            let folder = file.deletingLastPathComponent()
            let resolved = realpath(folder.path, nil).map { path in
                defer { free(path) }
                return String(cString: path) + "/" + file.lastPathComponent
            }
            return resolved == file.path ? [file.path] : [file.path] + (resolved.map { [$0] } ?? [])
        }.joined(separator: "\n")
    }
}

/// Slides to PDF or PowerPoint (.pptx) with Microsoft PowerPoint. Pictures of the
/// slides are drawn from the PDF.
enum PowerPointAutomation {
    private static let bundleID = ConvertApp.powerPoint.bundleID

    /// Its copy, "<id>.pptx" or the like, is "<id>-out.pptx" after a save as that.
    static let tidyHandler = OfficeScript.tidyHandler(bundleID: bundleID, kind: "presentation")

    // Variable names must not be PowerPoint terms ("saved" is one, and silently means
    // the presentation's property instead).
    // PowerPoint is asked for the presentation by its file (others may be open).
    // Just after opening it lists none for a moment, so it's asked again each second. Saving tries the path text PowerPoint's own
    // examples use, then a file. Whatever happens, `tidy` closes it afterwards.
    static let script = tidyHandler + """

        on run argv
            set outFile to POSIX file (item 1 of argv)
            set outText to outFile as text
            set didSave to false
            set failure to "not open"
            tell application id "\(bundleID)"
                with timeout of 200 seconds
                    try
                        repeat 30 times
                            set ourList to my ourNames(item -3 of argv)
                            if ourList is not {} then exit repeat
                            delay 1
                        end repeat
                        if ourList is {} then error "not open"
                        set thePres to presentation (item 1 of ourList as text)
                        if item 2 of argv is "pdf" then
                            set fileType to save as PDF
                        else
                            set fileType to save as Open XML presentation
                        end if
                        -- The first time, PowerPoint may ask for access to the folder.
                        if item 3 of argv is "front" then activate
                        try
                            save thePres in outText as fileType
                        on error
                            save thePres in outFile as fileType
                        end try
                        set didSave to true
                    on error errorText
                        set failure to errorText
                    end try
                end timeout
            end tell
            my tidy(item -2 of argv, item -1 of argv)
            if didSave then return "ok"
            error failure
        end run
        """

    static func convert(_ input: URL, to target: ConvertTarget, out: URL) async throws {
        let name = input.lastPathComponent
        let app = ConvertApp.powerPoint
        let turn = try await AppUse.current.turn(for: app)
        defer { turn.end() }
        let id = UUID().uuidString
        let source: URL
        do {
            source = try ConvertApp.stage(input, for: app, id: id)
        } catch {
            throw ConvertError.unreadable(name)
        }
        let result = app.folder.appendingPathComponent("\(id)-out.\(target == .powerPoint ? "pptx" : "pdf")")
        var tidied = false
        defer {
            if !tidied {
                try? FileManager.default.removeItem(at: source)
                try? FileManager.default.removeItem(at: result)
            }
        }
        try Task.checkCancellation()

        let wasRunning = await app.isRunning()
        let ours = OfficeScript.arguments(source: source, result: result, wasRunning: wasRunning)
        // PowerPoint's AppleScript `open` hangs, so the copy is opened the way a
        // double-click in Finder opens it, which also gives PowerPoint access to it.
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else {
            throw ConvertError.appFailed(name, app: app.fullName)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !app.hasWorked
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.open([source], withApplicationAt: appURL, configuration: configuration)
        } catch {
            log.error("PowerPoint didn't open the file")
            throw ConvertError.appFailed(name, app: app.fullName)
        }
        let output = await Osascript.run(script, arguments: [
            result.path, target == .powerPoint ? "pptx" : "pdf", app.hasWorked ? "back" : "front",
        ] + ours, deadline: 290)
        guard !Task.isCancelled, output == "ok", FileManager.default.fileExists(atPath: result.path) else {
            // Stopped or failed part-way: PowerPoint may still have it open.
            tidied = true
            ConvertApp.tidy(handler: tidyHandler, named: "tidyLater", arguments: Array(ours.suffix(2)),
                            quitting: !wasRunning, removing: [source, result], in: turn)
            try Task.checkCancellation()
            log.error("PowerPoint conversion failed")
            throw ConvertError.appFailed(name, app: app.fullName)
        }
        do {
            try FileManager.default.moveItem(at: result, to: out)
        } catch {
            throw ConvertError.failed(name)
        }
        app.hasWorked = true
        if !wasRunning { turn.cleanUp { await ConvertApp.waitUntilQuit(app) } }
    }
}

/// Spreadsheets to PDF or Excel (.xlsx) with Microsoft Excel. CSV is read from the
/// .xlsx by `XLSX`, so it comes out as UTF-8 (Excel's own CSV isn't).
enum ExcelAutomation {
    private static let bundleID = ConvertApp.excel.bundleID

    /// Its copy, "<id>.xlsx" or the like, is "<id>-out.xlsx" after a save.
    static let tidyHandler = OfficeScript.tidyHandler(bundleID: bundleID, kind: "workbook")

    // Excel has somebody allow every file and folder it's only told the path of, in windows that
    // may be hidden. What it's handed as a file (an alias) it may use without asking, though it then
    // says it can't open that: so it's handed the folder and the copy, and told the path after that.
    // Opened as from Finder, the copy would have Excel ask about links to other files.
    //
    // Closing a workbook while Excel is still saving it as a PDF crashes Excel, and whatever else is
    // open loses its changes. So the script waits for Excel, also after a Stop (see `convert`), and
    // says "ok" or "failed" only once Excel has answered and the copy is closed. If the answer never
    // came, Excel may be saving still: the script then closes nothing, and says something else.
    static let script = tidyHandler + """

        on wasStopped(theFolder)
            try
                set theNote to (POSIX file (theFolder & "/\(stopNote)")) as alias
                return true
            end try
            return false
        end wasStopped

        on isLost(errorNumber)
            -- No such process, no connection, no answer in time, stopped waiting, no answer yet.
            return errorNumber is in {-600, -609, -1712, -1711, -1718}
        end isLost

        on run argv
            set inPath to item 1 of argv
            set outPath to item 2 of argv
            set inText to (POSIX file inPath) as text
            set outText to (POSIX file outPath) as text
            set inFile to (POSIX file inPath) as alias
            set outFolder to (POSIX file (item 5 of argv)) as alias
            set didSave to false
            tell application id "\(bundleID)"
                with timeout of 3600 seconds
                    try
                        if item 4 of argv is "front" then activate
                        try
                            open workbook workbook file name outFolder
                        end try
                        try
                            open workbook workbook file name inFile update links do not update links read only true
                        on error
                            try
                                open workbook workbook file name inPath update links do not update links read only true
                            on error
                                open workbook workbook file name inText update links do not update links read only true
                            end try
                        end try
                        set ourList to my ourNames(item -3 of argv)
                        if ourList is {} then error "not open"
                        if my wasStopped(item 5 of argv) then error "stopped"
                        set theBook to workbook (item 1 of ourList as text)
                        if item 3 of argv is "pdf" then
                            set fileType to PDF file format
                        else
                            set fileType to workbook normal file format
                        end if
                        try
                            save workbook as theBook filename outPath file format fileType
                        on error errorText number errorNumber
                            if my isLost(errorNumber) or my wasStopped(item 5 of argv) then error errorText number errorNumber
                            save workbook as theBook filename outText file format fileType
                        end try
                        set didSave to true
                    on error number errorNumber
                        if my isLost(errorNumber) then return "lost"
                    end try
                end timeout
            end tell
            my tidy(item -2 of argv, item -1 of argv)
            if didSave then return "ok"
            return "failed"
        end run
        """

    /// In the conversion's folder after a Stop: the script then doesn't start saving.
    static let stopNote = "stopped"

    /// How long somebody waits for a workbook, and how long Excel is left to it after that.
    private static let patience = 290.0, limit = 900.0

    static func convert(_ input: URL, csv: Data?, to target: ConvertTarget, out: URL,
                        patience: Double = patience) async throws {
        let name = input.lastPathComponent
        let app = ConvertApp.excel
        let turn = try await AppUse.current.turn(for: app)
        defer { turn.end() }
        let id = UUID().uuidString
        // Excel may write a PDF per sheet next to the one asked for: it gets a folder
        // of its own, and every PDF in it is joined in the order they were made.
        let job = app.folder.appendingPathComponent(id, isDirectory: true)
        let source: URL
        do {
            source = try ConvertApp.stage(input, contents: csv, for: app, id: id)
        } catch {
            throw ConvertError.unreadable(name)
        }
        var tidied = false
        defer {
            if !tidied {
                try? FileManager.default.removeItem(at: source)
                try? FileManager.default.removeItem(at: job)
            }
        }
        do {
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
            ConvertApp.markStaged(job)
        } catch {
            throw ConvertError.failed(name)
        }
        try Task.checkCancellation()
        let format = target == .pdf ? "pdf" : "xlsx"
        let result = job.appendingPathComponent("\(id)-out.\(format)")

        let wasRunning = await app.isRunning()
        let ours = OfficeScript.arguments(source: source, result: result, wasRunning: wasRunning)
        let arguments = [source.path, result.path, format, app.hasWorked ? "back" : "front", job.path] + ours
        let working = Task { await Osascript.run(script, arguments: arguments, deadline: limit) }
        let output = await ConvertApp.unlessStopped(working, within: patience)
        let made = format == "pdf" ? madeFiles(in: job, ext: format)
            : FileManager.default.fileExists(atPath: result.path) ? [result] : []
        guard !Task.isCancelled, output == "ok", !made.isEmpty else {
            // Stopped or failed part-way: Excel may be writing still, so the script goes on, and closes
            // the workbook once it's done. Unless it says it has, the workbook and its files are left.
            tidied = true
            try? Data().write(to: job.appendingPathComponent(stopNote))
            turn.cleanUp {
                guard let end = await working.value, ["ok", "failed"].contains(end) else { return }
                for file in [source, job] { try? FileManager.default.removeItem(at: file) }
                if !wasRunning { await ConvertApp.waitUntilQuit(app) }
            }
            try Task.checkCancellation()
            log.error("Excel conversion failed")
            throw ConvertError.appFailed(name, app: app.fullName)
        }
        if made.count > 1 {
            _ = try await Converters.renamingErrors(name) {
                try await Converters.combinedPDF(made, out: out, stripLocation: false)
            }
        } else {
            do {
                try FileManager.default.moveItem(at: made[0], to: out)
            } catch {
                throw ConvertError.failed(name)
            }
        }
        app.hasWorked = true
        if !wasRunning { turn.cleanUp { await ConvertApp.waitUntilQuit(app) } }
    }

    /// The PDFs Excel wrote, oldest first (not its "~$" lock files).
    private static func madeFiles(in folder: URL, ext: String) -> [URL] {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        var made: [(url: URL, date: Date)] = []
        for item in items where item.pathExtension.lowercased() == ext {
            let fileName = item.lastPathComponent
            guard !fileName.hasPrefix("~$"), !fileName.hasPrefix("."),
                  let values = try? item.resourceValues(forKeys: Set(keys)), values.isRegularFile == true
            else { continue }
            made.append((item, values.creationDate ?? .distantPast))
        }
        made.sort { first, second in
            first.date == second.date
                ? first.url.lastPathComponent.localizedStandardCompare(second.url.lastPathComponent) == .orderedAscending
                : first.date < second.date
        }
        return made.map(\.url)
    }
}
