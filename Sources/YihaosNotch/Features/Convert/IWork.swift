import AppKit
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Convert")

/// Converts with Apple's Keynote, Numbers and Pages over AppleScript: their own files,
/// and slides, spreadsheets and Word documents when Microsoft Office isn't there.
///
/// The app gets a copy under the original's name (its tables and the PDF's title take
/// that name) in a folder of its own, is launched first if it isn't running (Pages
/// launched by opening a Word file doesn't answer scripts), is asked to open the copy, exports
/// it, and closes it without saving. Documents the user has open are never touched: only the one
/// whose id the app gave for the copy is, whatever others are called (see `steps`).
enum IWorkAutomation {
    /// What the app exports.
    enum Export: String, Sendable {
        case pdf, powerPoint, excel, csv, word, text

        var fileExtension: String {
            switch self {
            case .pdf: "pdf"
            case .powerPoint: "pptx"
            case .excel: "xlsx"
            case .csv: "csv"
            case .word: "docx"
            case .text: "txt"
            }
        }
    }

    /// Which exports each app makes.
    static func exports(for app: ConvertApp) -> [Export] {
        switch app {
        case .keynote: [.pdf, .powerPoint]
        case .numbers: [.pdf, .excel, .csv]
        case .pages: [.pdf, .word, .text]
        default: []
        }
    }

    /// Exports `input` with `app` to `out`. Throws `.notAllowed` when macOS was told
    /// not to let this app control it, `.appFailed` for anything else that goes wrong.
    static func convert(_ input: URL, csv: Data? = nil, with app: ConvertApp, to export: Export, out: URL) async throws {
        let name = input.lastPathComponent
        guard exports(for: app).contains(export), ConvertApp.isInstalled(app),
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)
        else { throw ConvertError.appFailed(name, app: app.fullName) }
        let turn = try await AppUse.current.turn(for: app)
        defer { turn.end() }
        let bundleID = app.bundleID
        let id = UUID().uuidString
        let job = app.folder.appendingPathComponent(id, isDirectory: true)
        // The script gets where it is a line each.
        let copy = job.appendingPathComponent(name.components(separatedBy: .newlines).joined(separator: " "))
        let base = input.deletingPathExtension().lastPathComponent
        let result = job.appendingPathComponent("out", isDirectory: true)
            .appendingPathComponent(base.isEmpty ? "Converted" : base)
            .appendingPathExtension(export.fileExtension)
        do {
            try ConvertApp.prepare(app.folder)
            try FileManager.default.createDirectory(at: result.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            if let csv {
                try csv.write(to: copy)
            } else {
                try ConvertApp.copy(input, to: copy)
            }
            ConvertApp.markStaged(job)
        } catch {
            try? FileManager.default.removeItem(at: job)
            throw ConvertError.unreadable(name)
        }
        var tidied = false
        defer { if !tidied { try? FileManager.default.removeItem(at: job) } }
        try Task.checkCancellation()

        let wasRunning = await app.isRunning()
        // Started here, hidden, so cleaning up later knows which run of the app is
        // this conversion's (not one the user started meanwhile). The ready script
        // then finds it running. Launching asks for nothing; only the script's Apple
        // events do.
        let launched = wasRunning ? nil : await launchOwned(at: appURL)
        // Only a run this conversion started quits when it's done.
        let quitting = Self.quitsAfterwards(wasRunning: wasRunning, launched: launched)
        // Launched here (or already running): the script only waits for it to answer,
        // so a stop can't leave behind an Apple event that starts it again.
        let ready = await Osascript.run(readyScript(bundleID: bundleID, launching: !wasRunning && launched == nil),
                                        deadline: 150) ?? ""
        guard ready.hasPrefix("ready") else {
            // Stopped or refused while macOS asked to allow control (or the app never
            // answered): the app this started goes again, unless someone has opened
            // something in it meanwhile. A Stop right after the launch can come before
            // the app takes a quit.
            if let launched {
                turn.cleanUp {
                    if await quitIfUntouched(app, launched: launched) { await ConvertApp.waitUntilQuit(app) }
                }
            }
            try Task.checkCancellation()
            log.error("\(app.name, privacy: .public) didn't answer: \(ready, privacy: .public)")
            throw ready == "denied" ? ConvertError.notAllowed(name, app: app.fullName)
                : ConvertError.appFailed(name, app: app.fullName)
        }
        let known = String(ready.dropFirst("ready".count))
        let outcome = await openAndExport(copy, known: known, with: app, to: export, result: result, quitting: quitting,
                                          removing: job, in: turn)
        guard outcome == "ok" else {
            tidied = true
            try Task.checkCancellation()
            log.error("\(app.name, privacy: .public) conversion failed: \(outcome ?? "timed out", privacy: .public)")
            if outcome == "denied" { throw ConvertError.notAllowed(name, app: app.fullName) }
            throw ConvertError.appFailed(name, app: app.fullName)
        }
        try Task.checkCancellation()
        do {
            if export == .text {
                // Pages ends lines the classic Mac way (CR): today's line feeds instead.
                try normalizedText(Data(contentsOf: result)).write(to: out)
            } else {
                try FileManager.default.moveItem(at: result, to: out)
            }
        } catch {
            throw ConvertError.failed(name)
        }
        app.hasWorked = true
        if quitting { turn.cleanUp { await ConvertApp.waitUntilQuit(app) } }
    }

    /// Has `copy` opened and exported to `result`: "ok", or what went wrong, nil if it took too long
    /// or was stopped. Unless it's "ok", the app is then put in order out of sight, and `job` removed.
    ///
    /// The app is left to answer when it's stopped while opening: it goes on to open the copy anyway,
    /// and the answer is what tells which document to close.
    static func openAndExport(_ copy: URL, known: String, with app: ConvertApp, to export: Export, result: URL, quitting: Bool,
                              removing job: URL, in turn: AppUse.Turn) async -> String? {
        let bundleID = app.bundleID
        let places = arguments(copy: copy, id: "", quitting: quitting)
        let opening = Task {
            await Osascript.run(openScript(bundleID: bundleID), arguments: [places[0], places[1], known], deadline: 90)
        }
        @Sendable func id(_ answer: String?) -> String? {
            answer.flatMap { $0.hasPrefix("opened\n") ? String($0.dropFirst("opened\n".count)) : nil }
        }
        var outcome = await unlessStopped(opening)
        if let id = id(outcome), !Task.isCancelled {
            outcome = await Osascript.run(script(for: app, bundleID: bundleID),
                                          arguments: arguments(copy: copy, id: id, quitting: quitting) + [result.path, export.rawValue],
                                          deadline: 290)
            if outcome == "ok", !FileManager.default.fileExists(atPath: result.path) { outcome = "no file" }
        }
        if outcome == "ok", !Task.isCancelled { return outcome }
        // Stopped or failed part-way: the app may still have it open.
        turn.cleanUp {
            let arguments = arguments(copy: copy, id: id(await opening.value) ?? "", quitting: quitting)
            ConvertApp.tidy(handler: handlers(bundleID: bundleID), arguments: arguments, quitting: quitting, removing: [job], in: turn)
        }
        return outcome == "ok" ? nil : outcome
    }

    /// What `task` comes to, or nil at once when the caller is stopped; the task goes on.
    private static func unlessStopped(_ task: Task<String?, Never>) async -> String? {
        let (answers, answer) = AsyncStream<String?>.makeStream()
        Task {
            answer.yield(await task.value)
            answer.finish()
        }
        for await value in answers { return value }
        return nil
    }

    /// Whether the app quits once the conversion is done: only the run this
    /// conversion launched itself (`launched`). Whenever that's uncertain it stays:
    /// a launch that reached a run the user opened just before, or a failed launch,
    /// after which the ready script starts the app and may reach a run the user
    /// opened meanwhile.
    static func quitsAfterwards(wasRunning: Bool, launched: Instance?) -> Bool {
        !wasRunning && launched != nil
    }

    /// A Numbers document's tables as CSV: `<base>.csv`, or a folder `<base>` with
    /// one per table. Numbers' own CSV export (values as Numbers shows them), rather
    /// than reading the .xlsx it saves: that puts each table's title above it as a
    /// row. Each file is tidied to match the CSV made from .xlsx files.
    static func csv(_ input: URL, folder: URL, base: String) async throws -> URL {
        let name = input.lastPathComponent
        let made = folder.appendingPathComponent(".\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: made) }
        try await convert(input, with: .numbers, to: .csv, out: made)
        do {
            let isFolder = (try? made.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            guard isFolder else {
                let out = folder.appendingPathComponent("\(base).csv")
                try CSV.tidied(Data(contentsOf: made)).write(to: out)
                return out
            }
            let tables = try FileManager.default.contentsOfDirectory(at: made, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "csv" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let out = folder.appendingPathComponent(Converters.folderName(base, of: "sheets"), isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            for table in tables {
                try Task.checkCancellation()
                let file = OutputNaming.available(base: CSV.fileName(table.deletingPathExtension().lastPathComponent),
                                                  ext: "csv", in: out)
                try CSV.tidied(Data(contentsOf: table)).write(to: file)
            }
            return out
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ConvertError.failed(name)
        }
    }

    /// UTF-8 text with line feeds and a final one.
    static func normalizedText(_ data: Data) -> Data {
        var text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if !text.hasSuffix("\n") { text += "\n" }
        return Data(text.utf8)
    }
}
