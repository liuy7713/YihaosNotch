import AppKit
import os

/// The apps that convert what macOS can't: Microsoft Office when it's installed, and
/// Apple's Keynote, Numbers and Pages otherwise (and always for their own files).
/// Each works on a copy in its own folder of ours under
/// ~/Library/Caches/com.yihao.YihaosNotch, and macOS asks once whether this app may
/// control it.
enum ConvertApp: String, CaseIterable, Sendable {
    case word, powerPoint, excel, keynote, numbers, pages

    /// Keynote, Numbers and Pages have had two identifiers: the newer first.
    var bundleIDs: [String] {
        switch self {
        case .word: ["com.microsoft.Word"]
        case .powerPoint: ["com.microsoft.Powerpoint"]
        case .excel: ["com.microsoft.Excel"]
        case .keynote: ["com.apple.Keynote", "com.apple.iWork.Keynote"]
        case .numbers: ["com.apple.Numbers", "com.apple.iWork.Numbers"]
        case .pages: ["com.apple.Pages", "com.apple.iWork.Pages"]
        }
    }

    /// The one installed, or the usual one.
    var bundleID: String {
        Self.installed()[self] ?? bundleIDs[0]
    }

    /// Short, for folders and the notch: "PowerPoint", "Keynote".
    var name: String {
        switch self {
        case .word: "Word"
        case .powerPoint: "PowerPoint"
        case .excel: "Excel"
        case .keynote: "Keynote"
        case .numbers: "Numbers"
        case .pages: "Pages"
        }
    }

    /// For sentences: "Microsoft PowerPoint", "Keynote".
    var fullName: String {
        isOffice ? "Microsoft \(name)" : name
    }

    var isOffice: Bool {
        [.word, .powerPoint, .excel].contains(self)
    }

    /// Where the app reads our copy of a file and writes what it makes.
    var folder: URL {
        if let foldersForTesting = Self.foldersForTesting { return foldersForTesting.appendingPathComponent(name, isDirectory: true) }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.yihao.YihaosNotch/\(name)", isDirectory: true)
    }

    func isRunning() async -> Bool {
        await Self.isSeen { bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } }
    }

    /// macOS's list of running apps is empty now and then for some milliseconds as an app
    /// starts, so only an app that's missing twice isn't running.
    nonisolated(nonsending) static func isSeen(pause: () async -> Void = { await moment() }, _ look: () -> Bool) async -> Bool {
        if look() { return true }
        await pause()
        return look()
    }

    /// Longer than that, also in a task that was cancelled.
    private static func moment() async {
        await withCheckedContinuation { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { done.resume() }
        }
    }

    /// Set after the app first converts something: from then on the notch stops
    /// saying it may ask for permission, and Office apps aren't brought to the front
    /// (the first time they may need to show their access dialog).
    var hasWorked: Bool {
        get { UserDefaults.standard.bool(forKey: "\(rawValue)ConversionWorked") }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "\(rawValue)ConversionWorked") }
    }

    // MARK: Installed apps

    /// Where tests have the apps' folders.
    @TaskLocal static var foldersForTesting: URL?

    /// Which apps tests pretend are installed.
    @TaskLocal static var installedForTesting: Set<ConvertApp>?

    /// Looked up at most every few seconds: the formats offered are worked out on
    /// every redraw, and someone may install an app while this one is running.
    private static let cache = OSAllocatedUnfairLock<(date: Date, apps: [ConvertApp: String])?>(initialState: nil)

    /// `--without-office` converts as if Microsoft Office weren't installed, to try
    /// Keynote, Numbers and Pages on a Mac that has both.
    private static let withoutOffice = CommandLine.arguments.contains("--without-office")

    static func isInstalled(_ app: ConvertApp) -> Bool {
        if let installedForTesting { return installedForTesting.contains(app) }
        return installed()[app] != nil
    }

    /// Each installed app and the identifier it has.
    private static func installed() -> [ConvertApp: String] {
        if let installedForTesting {
            return Dictionary(uniqueKeysWithValues: installedForTesting.map { ($0, $0.bundleIDs[0]) })
        }
        return cache.withLock { cached in
            if let cached, cached.date.timeIntervalSinceNow > -5 { return cached.apps }
            var apps: [ConvertApp: String] = [:]
            for app in allCases where !(withoutOffice && app.isOffice) {
                apps[app] = app.bundleIDs.first {
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
                }
            }
            cached = (Date.now, apps)
            return apps
        }
    }

    // MARK: Working copies

    /// Makes the folder. What an earlier conversion left in it isn't looked at here: it may be
    /// in use, or have been written in since. `sweep` can tell.
    static func prepare(_ work: URL) throws {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    /// Of a link, what it leads to: a copied link would have the original opened and changed.
    /// Of a file that's locked in Finder, an unlocked copy: a locked one couldn't be removed again,
    /// nor noted whose it is. Only the copy: a link inside a document isn't followed.
    static func copy(_ input: URL, to copy: URL) throws {
        try FileManager.default.copyItem(at: input.resolvingSymlinksInPath(), to: copy)
        func unlock(_ item: URL) throws {
            guard let info = WorkFolder.info(item) else { throw CocoaError(.fileReadUnknown) }
            let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
            if info.st_flags & locks != 0, lchflags(item.path, info.st_flags & ~locks) != 0 { throw CocoaError(.fileWriteNoPermission) }
            guard info.st_mode & S_IFMT == S_IFDIR else { return }
            // From the outside in: what's in a locked folder can still be unlocked.
            guard let names = SavedOutput.everything(in: item) else { throw CocoaError(.fileReadNoPermission) }
            for name in names { try unlock(item.appendingPathComponent(name)) }
        }
        do {
            try unlock(copy)
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    /// Notes on a copy just made for an app, or on the folder it's in, whose it is and that it's
    /// finished, for `sweep`.
    static func markStaged(_ item: URL, process: Int32 = getpid(), at date: Date = .now) {
        let note = Data("\(process) \(date.timeIntervalSince1970)".utf8)
        _ = note.withUnsafeBytes { setxattr(item.path, stagedNote, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
    }

    private static let stagedNote = "com.yihao.YihaosNotch.staged"

    private static func staged(_ item: URL) -> (process: Int32, date: Date)? {
        var note = [UInt8](repeating: 0, count: 100)
        let length = getxattr(item.path, stagedNote, &note, note.count, 0, XATTR_NOFOLLOW)
        guard length > 0 else { return nil }
        let parts = String(decoding: note.prefix(length), as: UTF8.self).split(separator: " ")
        guard parts.count == 2, let process = Int32(parts[0]), process > 0, let date = Double(parts[1]) else { return nil }
        return (process, Date(timeIntervalSince1970: date))
    }

    /// Removes the copies left in the apps' folders by a crash or a quit, at launch. Someone may
    /// have found one open in its app and written in it, so only those that are just as they
    /// were made go, a day later, and none while the app is running. The rest stay, also what an app
    /// went on to make once this one had quit: that has no note to go by.
    /// (The folders are this app's own, not the apps': looking in them asks for nothing.)
    @concurrent
    static func sweep(folder: @Sendable (ConvertApp) -> URL = { $0.folder },
                      isRunning: @Sendable (ConvertApp) async -> Bool = { await $0.isRunning() }, now: Date = .now) async {
        for app in allCases {
            let work = folder(app)
            // Not if it, or a folder it's in, is a link to somewhere else.
            guard let path = realpath(work.path, nil) else { continue }
            defer { free(path) }
            guard String(cString: path) == work.path, await !isRunning(app) else { continue }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [] {
                let item = work.appendingPathComponent(name)
                guard UUID(uuidString: String(name.prefix(36))) != nil,
                      let info = WorkFolder.info(item), info.st_uid == getuid(),
                      [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT),
                      let staged = staged(item), now.timeIntervalSince(staged.date) > WorkFolder.old,
                      !WorkFolder.isRunning(staged.process),
                      WorkFolder.isUnchanged(item, since: staged.date) else { continue }
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    /// Copies `input` into the app's folder under a name of its own, so the original is
    /// never opened (or locked, or changed) by the app. `contents` go into it instead, if given.
    static func stage(_ input: URL, contents: Data? = nil, for app: ConvertApp, id: String) throws -> URL {
        let work = app.folder
        try prepare(work)
        let copy = work.appendingPathComponent("\(id).\(input.pathExtension.lowercased())")
        if let contents {
            try contents.write(to: copy)
            markStaged(copy)
            return copy
        }
        try Self.copy(input, to: copy)
        // Not the original's date, which can lie ahead: `sweep` would take that for a change.
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: copy.path)
        markStaged(copy)
        return copy
    }

    /// After a failure or Stop: runs the app's `tidy` handler (or the one called `name`) with `arguments`, which
    /// closes whatever this conversion opened and quits the app if it launched it and
    /// nothing else is open, then deletes `files`. The conversion doesn't wait for it, but
    /// the next one in the same app does, and so does an update: the app may still be busy
    /// with the request that was cut off.
    static func tidy(handler: String, named name: String = "tidy", arguments: [String], quitting: Bool, removing files: [URL],
                     in turn: AppUse.Turn) {
        let call = arguments.indices.map { "item \($0 + 1) of argv" }.joined(separator: ", ")
        turn.cleanUp {
            _ = await Osascript.run(handler + """

                on run argv
                    my \(name)(\(call))
                end run
                """, arguments: arguments, deadline: 130)
            for file in files { try? FileManager.default.removeItem(at: file) }
            if quitting { await waitUntilQuit(turn.app) }
        }
    }

    /// What `task` comes to, or nil once the caller is stopped or `seconds` have passed; the task goes on.
    static func unlessStopped(_ task: Task<String?, Never>, within seconds: Double? = nil) async -> String? {
        let (answers, answer) = AsyncStream<String?>.makeStream()
        Task {
            answer.yield(await task.value)
            answer.finish()
        }
        let limit = seconds.map { seconds in
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                answer.finish()
            }
        }
        defer { limit?.cancel() }
        for await value in answers { return value }
        return nil
    }

    /// After a conversion quit the app it launched: waits a few seconds for it to go,
    /// so the next to use it doesn't find it still running (and leave it open).
    static func waitUntilQuit(_ app: ConvertApp) async {
        for _ in 0..<25 {
            guard await app.isRunning() else { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    // MARK: Password-protected files

    /// Whether `url` is a password-protected Office or iWork file. The apps would ask
    /// for the password in a window of their own and never open it for converting.
    /// Older Office files (.doc, .xls, .ppt) can't be told apart this cheaply: those
    /// fail when the app doesn't open them in time.
    static func isPasswordProtected(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "docx", "xlsx", "pptx":
            // An encrypted Office Open XML file isn't a zip but an older-style
            // compound file holding the encrypted zip.
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            let head = (try? handle.read(upToCount: 8)) ?? Data()
            return head == Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        case "key", "numbers", "pages":
            // Keynote, Numbers and Pages keep a password verifier at the top of the
            // document: a file in a package, an entry in a single-file document.
            let names = [".iwpv2", ".iwpv"]
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                return names.contains { FileManager.default.fileExists(atPath: url.appendingPathComponent($0).path) }
            }
            return names.contains { (try? XLSX.part($0, in: url, name: url.lastPathComponent)) != nil }
        default:
            return false
        }
    }
}
