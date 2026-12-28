import Foundation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Updater")

/// One update put in place, kept on disk until the new version has shown that it starts.
/// Written by the copy that installs it and then by the watcher (`UpdateWatcher`); the new
/// version only reads it, and each launch of that answers with an `UpdateReport` of its own.
struct UpdateAttempt: Codable, Equatable, Sendable {
    /// A version, and the very program file it is: another copy of the same build differs.
    struct Copy: Codable, Equatable, Sendable {
        var version: String
        var build: Int
        var program: ProgramFile
    }

    enum Phase: String, Codable, Sendable {
        /// About to be put in place.
        case prepared
        /// In place; the restart may still be waiting for a conversion.
        case placed
        /// The watcher is opening the new version, and looks after it.
        case opening
        /// The previous version is being put back.
        case restoring
    }

    var id = UUID()
    var old: Copy
    var new: Copy
    /// Where the app is.
    var app: String
    /// A folder made for this attempt alone, on the app's volume (see `keepsake`).
    var folder: String
    /// Where the previous version is, inside `folder`.
    var previous: String
    var phase = Phase.prepared

    var appURL: URL { URL(fileURLWithPath: app) }
    var previousURL: URL { URL(fileURLWithPath: previous) }

    /// A file in `folder` that says which attempt it belongs to: without it, the folder isn't
    /// deleted, whatever a record says.
    var keepsake: URL { URL(fileURLWithPath: folder).appendingPathComponent("attempt-\(id.uuidString)") }

    /// The previous version is still where it was put.
    var isIntact: Bool { ProgramFile(of: previousURL) == old.program }

    /// Deletes what was kept for it: the previous version, or the one that didn't start.
    func deleteKept() {
        guard FileManager.default.fileExists(atPath: keepsake.path) else { return }
        do {
            try FileManager.default.removeItem(atPath: folder)
        } catch {
            log.error("couldn't delete what was kept for the update: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// An app's program file as the disk knows it. It stays the same when the app is moved or
/// exchanged, and differs for any other copy, also of the same build.
struct ProgramFile: Codable, Equatable, Sendable {
    var device: Int32
    var inode: UInt64
    var size: Int64
    var modified: Int
    var modifiedNanoseconds: Int

    init(device: Int32 = 0, inode: UInt64, size: Int64 = 0, modified: Int = 0, modifiedNanoseconds: Int = 0) {
        self.device = device
        self.inode = inode
        self.size = size
        self.modified = modified
        self.modifiedNanoseconds = modifiedNanoseconds
    }

    /// Read afresh; nil if there's no app at `bundle`.
    init?(of bundle: URL) {
        guard let path = Self.path(in: bundle) else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        self.init(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                  modified: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec)
    }

    static func path(in bundle: URL) -> String? {
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        guard let name = info?["CFBundleExecutable"] as? String, !name.isEmpty, !name.contains("/") else { return nil }
        return bundle.appendingPathComponent("Contents/MacOS").appendingPathComponent(name).path
    }
}

/// One process, from its start to its end: its number alone may be another's later.
struct Launch: Codable, Hashable, Sendable {
    var pid: Int32
    /// When it started, in microseconds.
    var started: UInt64

    static let current = Launch(pid: getpid(), started: Launch.info(getpid()).map(began) ?? 0)

    static func began(_ info: proc_bsdinfo) -> UInt64 { info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec }

    /// Nil, with the reason in `errno`, if the kernel doesn't say.
    static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }
}

/// What one launch of the new version says about its start, once.
struct UpdateReport: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        /// It finished starting, and was still answering ten seconds later.
        case started
        /// It started, and was quit before those ten seconds were up.
        case quit
        /// It left the running to another copy before it started anything.
        case gaveWay
    }

    var attempt: UUID
    var launch: Launch
    var outcome: Outcome
}

/// The attempt, and beside it a report for each launch of each attempt: every file has one
/// writer at a time and is replaced whole, so no copy can undo what another has said.
struct UpdateRecords: Sendable {
    let folder: URL

    /// By bundle identifier, so that a test copy with its own never meets the real app's.
    static let standard = UpdateRecords(folder: URL.applicationSupportDirectory
        .appending(path: "YihaosNotch/update/\(Bundle.main.bundleIdentifier ?? "none")", directoryHint: .isDirectory))

    private var attemptFile: URL { folder.appendingPathComponent("attempt.json") }
    private var reportFolder: URL { folder.appendingPathComponent("reports") }

    /// Nil when there's none, or it can't be read: then nothing is done about it.
    var attempt: UpdateAttempt? { read(attemptFile) }

    func write(_ attempt: UpdateAttempt) throws { try write(attempt, to: attemptFile) }

    func write(_ report: UpdateReport) throws {
        let launch = report.launch
        try write(report, to: reportFolder.appendingPathComponent("\(report.attempt.uuidString)-\(launch.pid)-\(launch.started).json"))
    }

    /// What each launch of the attempt's new version has said.
    func reports(on attempt: UpdateAttempt) -> [Launch: UpdateReport.Outcome] {
        let reports = files(of: attempt).compactMap { read($0) as UpdateReport? }.filter { $0.attempt == attempt.id }
        return Dictionary(reports.map { ($0.launch, $0.outcome) }, uniquingKeysWith: { a, _ in a })
    }

    /// The attempt is over. A later one's record stays.
    func clear(_ attempt: UpdateAttempt) {
        if self.attempt?.id == attempt.id { try? FileManager.default.removeItem(at: attemptFile) }
        clearReports(on: attempt)
    }

    func clearReports(on attempt: UpdateAttempt) {
        for file in files(of: attempt) { try? FileManager.default.removeItem(at: file) }
        // Only if it's empty.
        rmdir(reportFolder.path)
    }

    private func files(of attempt: UpdateAttempt) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: reportFolder.path)) ?? []
        return names.filter { $0.hasPrefix(attempt.id.uuidString) }.map { reportFolder.appendingPathComponent($0) }
    }

    private func read<Value: Decodable>(_ file: URL) -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func write(_ value: some Encodable, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}

/// Previous versions that couldn't be put back. Each has a folder of its own, with a note of
/// the app it belongs to: nothing is ever replaced, and only an app's own are deleted.
struct KeptVersions: Sendable {
    private struct Note: Codable {
        /// Where the app is that this is a previous version of.
        var app: String
        var program: ProgramFile
    }

    let folder: URL

    private static let root = URL.applicationSupportDirectory.appending(path: "YihaosNotch/Previous Version", directoryHint: .isDirectory)
    /// By bundle identifier, as for `UpdateRecords`.
    static let standard = KeptVersions(folder: root.appending(path: Bundle.main.bundleIdentifier ?? "none", directoryHint: .isDirectory))

    /// Whether `app` is such a version, of whichever app: it belongs in Applications.
    static func holds(_ app: URL) -> Bool {
        app.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/")
    }

    /// Moves `previous` out of the temporary folder to where it stays and can be found, and
    /// returns the place. On another volume it's a copy.
    func keep(_ previous: URL, of attempt: UpdateAttempt) throws -> URL {
        let own = folder.appendingPathComponent(attempt.id.uuidString), place = own.appendingPathComponent(UpdateInstaller.appName)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        if renamex_np(previous.path, place.path, UInt32(RENAME_EXCL)) != 0 {
            guard errno != EEXIST else { throw UpdateInstaller.Failure.swap }
            do {
                try FileManager.default.copyItem(at: previous, to: place)
            } catch {
                try? FileManager.default.removeItem(at: place)
                rmdir(own.path)
                throw error
            }
        }
        // (Without a note, it's never deleted.)
        if let program = ProgramFile(of: place) {
            try? JSONEncoder().encode(Note(app: attempt.app, program: program)).write(to: own.appendingPathComponent("app.json"), options: .atomic)
        }
        return place
    }

    /// The app at `app` has been updated, and needs none of its own any more. One that runs, or
    /// was changed, stays, and so does anything else in there.
    func removeAll(of app: String, isRunning: (URL) -> Bool = { UpdateWatcher.mayRun($0) }) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let own = folder.appendingPathComponent(name), place = own.appendingPathComponent(UpdateInstaller.appName)
            let file = own.appendingPathComponent("app.json")
            guard let data = try? Data(contentsOf: file), let note = try? JSONDecoder().decode(Note.self, from: data),
                  note.app == app else { continue }
            if FileManager.default.fileExists(atPath: place.path) {
                guard ProgramFile(of: place) == note.program, !isRunning(place),
                      (try? FileManager.default.removeItem(at: place)) != nil else { continue }
            }
            try? FileManager.default.removeItem(at: file)
            // Only if they're empty.
            rmdir(own.path)
        }
        rmdir(folder.path)
    }
}

/// What the version that's back says in Settings, once. Kept apart from the attempt, which is
/// gone by then.
struct UpdateNotice: Equatable, Sendable {
    /// The version that didn't start.
    var failed: AppVersion
    /// The previous version couldn't be put back in its place, and runs from here instead.
    var keptAt: String?

    private static let key = "updateNotice"

    func save(in defaults: UserDefaults, system: String = UpdateService.system) {
        var values = ["failed": failed.description]
        values["keptAt"] = keptAt
        defaults.set(values, forKey: Self.key)
        UpdateService.refuse(failed, system: system, in: defaults)
    }

    /// The notice, which is then gone; nil if there's none, or a later version is running.
    static func take(from defaults: UserDefaults, current: AppVersion?) -> UpdateNotice? {
        guard let values = defaults.dictionary(forKey: key) as? [String: String] else { return nil }
        defaults.removeObject(forKey: key)
        guard let failed = values["failed"].flatMap(AppVersion.init), let current, current < failed else { return nil }
        return UpdateNotice(failed: failed, keptAt: values["keptAt"])
    }
}

/// The new version's side: it says how its start went, and tidies up what an earlier attempt
/// left behind.
@MainActor
final class UpdateArrival {
    /// How long it must have been running, and still answer.
    static let proof: Duration = .seconds(10)

    private let records: UpdateRecords
    private let attempt: UpdateAttempt
    private let launch: Launch
    private var launched = false
    private var reported = false

    private init(records: UpdateRecords, attempt: UpdateAttempt, launch: Launch) {
        self.records = records
        self.attempt = attempt
        self.launch = launch
    }

    /// At launch, before anything else. Returns the attempt this copy has to answer for, if
    /// it was just installed.
    static func begin(records: UpdateRecords = .standard, app: URL = Bundle.main.bundleURL,
                      defaults: UserDefaults = .standard,
                      launch: Launch = .current,
                      isWatched: (UpdateAttempt) -> Bool = { UpdateWatcher.mayRun($0.previousURL) }) -> UpdateArrival? {
        guard let attempt = records.attempt, attempt.app == app.path else { return nil }
        let program = ProgramFile(of: app)
        if let program, program == attempt.new.program { return UpdateArrival(records: records, attempt: attempt, launch: launch) }
        // Another copy than the one installed. While the watcher is at work, it's left to that.
        guard !isWatched(attempt) else { return nil }
        if attempt.phase == .restoring, program == attempt.old.program, let failed = AppVersion(attempt.new.version) {
            // The watcher was ended between putting this version back and saying so.
            UpdateNotice(failed: failed).save(in: defaults)
        }
        attempt.deleteKept()
        records.clear(attempt)
        return nil
    }

    /// The app has finished starting.
    func didLaunch(proof: Duration = UpdateArrival.proof, grace: Duration = .seconds(5),
                   kept: KeptVersions = .standard,
                   isWatched: @escaping (UpdateAttempt) -> Bool = { UpdateWatcher.mayRun($0.previousURL) }) {
        launched = true
        Task {
            // On the main thread, so this only goes on if that still answers.
            try? await Task.sleep(for: proof)
            // (The watcher clears the record once this is reported.)
            let isCurrent = records.attempt?.id == attempt.id && ProgramFile(of: attempt.appURL) == attempt.new.program
            report(.started)
            // From a time an update of this app couldn't be put back.
            if isCurrent { kept.removeAll(of: attempt.app) }
            try? await Task.sleep(for: grace)
            // The watcher tidies up. Without one (it was ended, or the app was quit before the
            // restart and opened by hand), this does.
            guard records.attempt?.id == attempt.id, !isWatched(attempt) else { return }
            attempt.deleteKept()
            records.clear(attempt)
        }
    }

    /// The app is quitting in an orderly way: not a failure.
    func willQuit() { report(launched ? .quit : .gaveWay) }

    private func report(_ outcome: UpdateReport.Outcome) {
        guard !reported else { return }
        reported = true
        do {
            try records.write(UpdateReport(attempt: attempt.id, launch: launch, outcome: outcome))
            log.info("the update's start: \(outcome.rawValue, privacy: .public)")
        } catch {
            log.error("couldn't note the update's start: \(error.localizedDescription, privacy: .public)")
        }
    }
}
