import Foundation

/// The AppleScript sent to Keynote, Numbers and Pages.
extension IWorkAutomation {
    // Variable names must not be terms of the app's dictionary: one that is ("saved"
    // in PowerPoint) silently means the app's property instead.

    /// Waits until the app answers, then lists the ids of the documents already open:
    /// "ready", then one id per line. "denied" when macOS was told not to let this app
    /// control it. The first time, this is where macOS asks; the question can wait for
    /// an answer for two minutes. With `launching`, the app is launched first if it
    /// isn't running; without, an app that isn't running (it was quit meanwhile) is
    /// "gone" and never started again: one launch per conversion.
    static func readyScript(bundleID: String, launching: Bool) -> String {
        """
        on run argv
        \(launching ? "    tell application id \"\(bundleID)\" to launch"
            : "    if not (application id \"\(bundleID)\" is running) then return \"gone\"")
            repeat 40 times
        \(launching ? "" : "        if not (application id \"\(bundleID)\" is running) then return \"gone\"")
                try
                    tell application id "\(bundleID)"
                        with timeout of 120 seconds
                            set idList to id of every document
                        end timeout
                    end tell
                    set AppleScript's text item delimiters to linefeed
                    return "ready" & linefeed & (idList as text)
                on error errorText number errorNumber
                    if errorNumber is -1743 then return "denied"
                end try
                delay 0.5
            end repeat
            return "not ready"
        end run
        """
    }

    /// Opens the copy, exports it and closes it, always the document with the id the app gave when
    /// asked to open that very file. Never one that only has its name, which somebody's own import of
    /// the original has too, and never another when it's gone.
    ///
    /// `isOurs` asks again before anything is done with it: the id is one document's, and that's
    /// still where the copy was put. Only an imported one may have no place yet; once it has one of
    /// its own, somebody saved it, and it's left open.
    ///
    /// `tidy` closes it without saving, then quits if asked and nothing else is open. Without an id
    /// (the app didn't answer in time) only a document at the copy's own place is ours; it may open
    /// only now, so that's waited for a few seconds. It does nothing if the app isn't running: it
    /// runs after a stop too, and an Apple event to an app that has quit would launch it again.
    ///
    /// Asks the app only through `asking`, so that tests can stand in for it.
    static let steps = """
        on isOurs(ourPlaces, docKind, docId)
            set seen to 0
            repeat with openId in my openIds()
                if (openId as text) is docId then set seen to seen + 1
            end repeat
            if seen is not 1 then return false
            set docPlace to my placeOf(docId)
            if docPlace is "" then return docKind is "imported"
            -- A document that's a folder.
            if docPlace ends with "/" then set docPlace to text 1 thru -2 of docPlace
            considering case
                return (paragraphs of ourPlaces) contains docPlace
            end considering
        end isOurs

        on openOurs(ourPlaces, docKind, knownIds)
            if not my isRunning() then return "gone"
            try
                set docId to my openCopy(paragraph 1 of ourPlaces)
                if docId is "" or (paragraphs of knownIds) contains docId then return "not open"
                if not my isOurs(ourPlaces, docKind, docId) then return "not sure"
                return "opened" & linefeed & docId
            on error errorText number errorNumber
                if errorNumber is -1743 then return "denied"
                return "not open: " & errorText
            end try
        end openOurs

        on exportOurs(ourPlaces, docKind, docId, quitting, outPath, exportKind)
            -- Quit meanwhile: nothing to export, and nothing to start again.
            if not my isRunning() then return "gone"
            set outcome to "ok"
            try
                if not my isOurs(ourPlaces, docKind, docId) then error "not sure"
                my exportDoc(docId, outPath, exportKind)
                if not my isOurs(ourPlaces, docKind, docId) then error "not sure"
            on error errorText number errorNumber
                set outcome to errorText
                if errorNumber is -1743 then set outcome to "denied"
            end try
            my tidy(ourPlaces, docKind, docId, quitting)
            return outcome
        end exportOurs

        on tidy(ourPlaces, docKind, docId, quitting)
            if not my isRunning() then return
            try
                if docId is not "" then
                    if my isOurs(ourPlaces, docKind, docId) then my closeOurs(docId)
                else
                    my closeByPlace(ourPlaces)
                end if
            end try
            try
                if quitting is "quit" and my isRunning() then my quitIfEmpty()
            end try
        end tidy

        on closeByPlace(ourPlaces)
            repeat 5 times
                if not my isRunning() then return
                repeat with openId in my openIds()
                    set docId to openId as text
                    -- Closed since, or not answering for it: not ours for now.
                    try
                        if my isOurs(ourPlaces, "", docId) then
                            my closeOurs(docId)
                            return
                        end if
                    end try
                end repeat
                delay 1
            end repeat
        end closeByPlace
        """

    /// `isRunning` sends nothing: anything sent to an app that isn't running would start it again.
    private static func asking(bundleID: String) -> String {
        """
        on isRunning()
            return application id "\(bundleID)" is running
        end isRunning

        on openCopy(ourPath)
            set ourFile to POSIX file ourPath
            tell application id "\(bundleID)"
                with timeout of 60 seconds
                    return (id of (open ourFile)) as text
                end timeout
            end tell
        end openCopy

        on openIds()
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    return (id of every document) as list
                end timeout
            end tell
        end openIds

        on placeOf(docId)
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    set docFile to file of (first document whose id is docId)
                end timeout
            end tell
            if docFile is missing value then return ""
            return POSIX path of docFile
        end placeOf

        on closeOurs(docId)
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    close (first document whose id is docId) saving no
                end timeout
            end tell
        end closeOurs

        on quitIfEmpty()
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    if (count of documents) is 0 then quit
                end timeout
            end tell
        end quitIfEmpty
        """
    }

    static func handlers(bundleID: String) -> String { steps + "\n\n" + asking(bundleID: bundleID) }

    /// What the export and the clean-up take first: where the copy is, whether the app imports it,
    /// the id it got ("" if that isn't known), and whether to quit.
    static func arguments(copy: URL, id: String, quitting: Bool) -> [String] {
        [OfficeScript.list([copy]), kind(of: copy), id, quitting ? "quit" : "stay"]
    }

    /// The apps' own documents have a place from the start.
    static func kind(of copy: URL) -> String {
        ["key", "numbers", "pages"].contains(copy.pathExtension.lowercased()) ? "own" : "imported"
    }

    /// Opens the copy the way it was put there: "opened" and its id on a line each, "denied", or what
    /// went wrong. The app is asked itself, as only its answer tells this document from any other that
    /// opens at the same moment. That also lets the sandboxed app read the file.
    static func openScript(bundleID: String) -> String {
        handlers(bundleID: bundleID) + """

        on run argv
            return my openOurs(item 1 of argv, item 2 of argv, item 3 of argv)
        end run
        """
    }

    /// The export command for each format the app makes, chosen by `exportKind`.
    static func exportCommands(for app: ConvertApp) -> String {
        let commands: [(Export, String)] = exports(for: app).map { export in
            let command = switch (app, export) {
            case (.keynote, .pdf): "export theDoc to outFile as PDF with properties {PDF image quality:Best}"
            case (.keynote, _): "export theDoc to outFile as Microsoft PowerPoint"
            case (.numbers, .pdf): "export theDoc to outFile as PDF with properties {image quality:Best}"
            // Each table becomes a worksheet of its own, without Numbers' list of them.
            case (.numbers, .excel): "export theDoc to outFile as Microsoft Excel with properties {exclude summary worksheet:true}"
            // A file, or a folder with one per table.
            case (.numbers, _): "export theDoc to outFile as CSV"
            case (.pages, .pdf): "export theDoc to outFile as PDF with properties {image quality:Best}"
            case (.pages, .word): "export theDoc to outFile as Microsoft Word"
            default: "export theDoc to outFile as unformatted text"
            }
            return (export, command)
        }
        var lines: [String] = []
        for (index, (export, command)) in commands.enumerated() {
            lines.append("\(index == 0 ? "if" : "else if") exportKind is \"\(export.rawValue)\" then")
            lines.append("    \(command)")
        }
        lines.append("else")
        lines.append("    error \"unknown format\"")
        lines.append("end if")
        return lines.map { String(repeating: " ", count: 16) + $0 }.joined(separator: "\n")
    }

    /// Exports the document with that id and closes it. Returns "ok", "denied", or what went wrong.
    static func script(for app: ConvertApp, bundleID: String) -> String {
        handlers(bundleID: bundleID) + """

        on exportDoc(docId, outPath, exportKind)
            set outFile to POSIX file outPath
            tell application id "\(bundleID)"
                with timeout of 200 seconds
                    set theDoc to first document whose id is docId
        \(exportCommands(for: app))
                end timeout
            end tell
        end exportDoc

        on run argv
            return my exportOurs(item 1 of argv, item 2 of argv, item 3 of argv, item 4 of argv, item 5 of argv, item 6 of argv)
        end run
        """
    }
}
