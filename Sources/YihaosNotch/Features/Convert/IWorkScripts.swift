import Foundation

/// The AppleScript sent to Keynote, Numbers and Pages.
extension IWorkAutomation {
    // Variable names must not be terms of the app's dictionary: one that is ("saved"
    // in PowerPoint) silently means the app's property instead. `file name` is a
    // Keynote term, so the copy's name is `copyName`.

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

    /// The ids of the documents this conversion opened: new since `readyScript`, and
    /// either in the job's folder or imported under the copy's name. Of several new ones with
    /// that name none is taken, as somebody may be opening the original just now.
    ///
    /// Each is asked about by its id: a place in the list is another document's as soon as
    /// something opens or comes to the front.
    private static func ourDocumentsHandler(bundleID: String) -> String {
        """
        on ourDocs(jobId, knownIds, importName, copyName)
            set found to {}
            set imported to {}
            tell application id "\(bundleID)"
                repeat with openId in (get id of every document)
                    try
                        set docId to openId as text
                        if knownIds does not contain docId then
                            set docPath to ""
                            try
                                set docPath to POSIX path of (get file of (first document whose id is docId))
                            end try
                            set docName to (name of (first document whose id is docId)) as text
                            if docPath contains jobId then
                                set end of found to docId
                            else if docPath is "" and (docName is importName or docName is copyName) then
                                set end of imported to docId
                            end if
                        end if
                    end try
                end repeat
            end tell
            if (count of imported) is 1 then return found & imported
            return found
        end ourDocs
        """
    }

    /// Closes what this conversion opened, then quits if asked and nothing else is open.
    /// Does nothing if the app isn't running: this runs after a stop too, and an Apple
    /// event to an app that has quit would launch it again.
    static func tidyHandler(bundleID: String) -> String {
        ourDocumentsHandler(bundleID: bundleID) + """

        on tidy(jobId, knownIds, importName, copyName, quitting)
            if not (application id "\(bundleID)" is running) then return
            tell application id "\(bundleID)"
                with timeout of 120 seconds
                    try
                        repeat with docId in my ourDocs(jobId, knownIds, importName, copyName)
                            close (first document whose id is (docId as text)) saving no
                        end repeat
                    end try
                    try
                        if quitting is "quit" and (count of documents) is 0 then quit
                    end try
                end timeout
            end tell
        end tidy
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

    /// Waits up to 30 seconds for the copy to open, exports it, and closes it. Returns
    /// "ok", "denied", or what went wrong.
    static func script(for app: ConvertApp, bundleID: String) -> String {
        tidyHandler(bundleID: bundleID) + """

        on run argv
            set outFile to POSIX file (item 1 of argv)
            set exportKind to item 2 of argv
            set jobId to item 3 of argv
            set knownIds to item 4 of argv
            set importName to item 5 of argv
            set copyName to item 6 of argv
            set outcome to "not open"
            -- Quit meanwhile: nothing to export, and nothing to start again.
            if not (application id "\(bundleID)" is running) then return "gone"
            tell application id "\(bundleID)"
                with timeout of 200 seconds
                    try
                        set theDoc to missing value
                        repeat 60 times
                            set found to my ourDocs(jobId, knownIds, importName, copyName)
                            if found is not {} then
                                set theDoc to first document whose id is (item 1 of found)
                                exit repeat
                            end if
                            delay 0.5
                        end repeat
                        if theDoc is missing value then error "not open"
        \(exportCommands(for: app))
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
            my tidy(jobId, knownIds, importName, copyName, item 7 of argv)
            return outcome
        end run
        """
    }
}
