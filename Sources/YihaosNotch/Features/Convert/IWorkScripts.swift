import Foundation

/// The AppleScript sent to Keynote, Numbers and Pages.
extension IWorkAutomation {
    // Variable names must not be terms of the app's dictionary: one that is ("saved"
    // in PowerPoint) silently means the app's property instead. `file name` is a
    // Keynote term, so the copy's names are `copyNames`.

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

    /// `ourDocs` lists the ids of the documents this conversion opened: new since `readyScript`,
    /// and open from the very place the copy was put in. An imported file has no place yet, only the
    /// copy's name, so it counts only while it's the one new document like that: with two, one may be
    /// somebody's, who opened the original just now, and neither is taken. The app adds a number to
    /// the name when it has a document called that, open or just saved in iCloud: "Report 2".
    ///
    /// Each is asked about by its id, which stays the same: a place in the list is another's as soon
    /// as something opens or comes to the front. An id that two have says nothing.
    ///
    /// `tidy` closes those without saving, then quits if asked and nothing else is open. It does
    /// nothing if the app isn't running: it runs after a stop too, and an Apple event to an app that
    /// has quit would launch it again. `tidyLater` is for after a stop: the app may open the copy
    /// only now, so that's waited for a few seconds. All of them for an imported one: the first of
    /// that name may not be ours.
    ///
    /// Asks the app only through `asking`, so that tests can stand in for it.
    static let choosing = """
        on ourDocs(ourPlaces, knownIds, copyNames)
            set {placed, imported} to {{}, {}}
            set allIds to my openIds()
            repeat with openId in allIds
                set docId to openId as text
                set seen to 0
                repeat with otherId in allIds
                    if (otherId as text) is docId then set seen to seen + 1
                end repeat
                if seen is 1 and (paragraphs of knownIds) does not contain docId then
                    -- Closed since, or not answering for it: not ours for now.
                    try
                        set docPlace to my placeOf(docId)
                        -- A document that's a folder.
                        if docPlace ends with "/" then set docPlace to text 1 thru -2 of docPlace
                        considering case
                            if docPlace is "" then
                                if my isCopyName(my nameOf(docId), copyNames) then set end of imported to docId
                            else if (paragraphs of ourPlaces) contains docPlace then
                                set end of placed to docId
                            end if
                        end considering
                    end try
                end if
            end repeat
            if (count of placed) is 1 then return placed
            if placed is {} and (count of imported) is 1 then return imported
            return {}
        end ourDocs

        on isCopyName(docName, copyNames)
            considering case
                repeat with oneName in paragraphs of copyNames
                    set copyName to oneName as text
                    if docName is copyName then return true
                    if copyName is not "" and docName starts with (copyName & " ") and (count of docName) > (count of copyName) + 1 then
                        set isNumber to true
                        repeat with sign in characters ((count of copyName) + 2) thru -1 of docName
                            if "0123456789" does not contain (sign as text) then set isNumber to false
                        end repeat
                        if isNumber then return true
                    end if
                end repeat
            end considering
            return false
        end isCopyName

        on tidy(ourPlaces, knownIds, copyNames, quitting)
            if not my isRunning() then return
            try
                repeat with docId in my ourDocs(ourPlaces, knownIds, copyNames)
                    my closeOurs(docId as text)
                end repeat
            end try
            try
                if quitting is "quit" then my quitIfEmpty()
            end try
        end tidy

        on tidyLater(ourPlaces, knownIds, copyNames, quitting)
            repeat 5 times
                if not my isRunning() then return
                if my ourDocs(ourPlaces, knownIds, "") is not {} then exit repeat
                delay 1
            end repeat
            my tidy(ourPlaces, knownIds, copyNames, quitting)
        end tidyLater
        """

    /// `isRunning` sends nothing: anything sent to an app that isn't running would start it again.
    private static func asking(bundleID: String) -> String {
        """
        on isRunning()
            return application id "\(bundleID)" is running
        end isRunning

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

        on nameOf(docId)
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    return (name of (first document whose id is docId)) as text
                end timeout
            end tell
        end nameOf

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

    static func tidyHandler(bundleID: String) -> String { choosing + "\n\n" + asking(bundleID: bundleID) }

    /// What the script ends with and the clean-up takes: where the copy is, what was open before,
    /// what the copy is called while it has no place, and whether to quit.
    static func arguments(copy: URL, known: String, quitting: Bool) -> [String] {
        [OfficeScript.list([copy]), known, [copy.deletingPathExtension().lastPathComponent, copy.lastPathComponent].joined(separator: "\n"),
         quitting ? "quit" : "stay"]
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

    /// Waits up to 30 seconds for the copy to open, exports it, and closes it. Returns
    /// "ok", "denied", or what went wrong.
    static func script(for app: ConvertApp, bundleID: String) -> String {
        tidyHandler(bundleID: bundleID) + """

        on run argv
            set outFile to POSIX file (item 1 of argv)
            set exportKind to item 2 of argv
            set ourPlaces to item 3 of argv
            set knownIds to item 4 of argv
            set copyNames to item 5 of argv
            set outcome to "not open"
            -- Quit meanwhile: nothing to export, and nothing to start again.
            if not (application id "\(bundleID)" is running) then return "gone"
            tell application id "\(bundleID)"
                with timeout of 200 seconds
                    try
                        set theDoc to missing value
                        repeat 60 times
                            set found to my ourDocs(ourPlaces, knownIds, copyNames)
                            if found is not {} then
                                set theDoc to first document whose id is (item 1 of found)
                                exit repeat
                            end if
                            delay 0.5
                        end repeat
                        if theDoc is missing value then error "not open"
        \(exportCommands(for: app))
                        -- Another opened meanwhile that may be the copy as well: then it isn't known
                        -- which one this was.
                        if my ourDocs(ourPlaces, knownIds, copyNames) is not found then error "not sure"
                        set outcome to "ok"
                    on error errorText number errorNumber
                        if errorNumber is -1743 then
                            set outcome to "denied"
                        else
                            set outcome to errorText
                        end if
                    end try
                end timeout
            end tell
            my tidy(ourPlaces, knownIds, copyNames, item 6 of argv)
            return outcome
        end run
        """
    }
}
