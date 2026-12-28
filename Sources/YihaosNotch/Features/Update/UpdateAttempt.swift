import Foundation
import os

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Updater")

/// One update put in place, kept on disk until the new version has shown that it starts.
/// Written by the copy that installs it and then by the watcher (`UpdateWatcher`); the new
/// version only reads it, and answers with an `UpdateReport`.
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

/// What the new version says about its start, once.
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
    var outcome: Outcome
}

/// The attempt and the report, each in a file with one writer at a time, replaced whole.
struct UpdateRecords: Sendable {
    let folder: URL

    /// By bundle identifier, so that a test copy with its own never meets the real app's.
    static let standard = UpdateRecords(folder: URL.applicationSupportDirectory
        .appending(path: "YihaosNotch/update/\(Bundle.main.bundleIdentifier ?? "none")", directoryHint: .isDirectory))

    private var attemptFile: URL { folder.appendingPathComponent("attempt.json") }
    private var reportFile: URL { folder.appendingPathComponent("report.json") }

    /// Nil when there's none, or it can't be read: then nothing is done about it.
    var attempt: UpdateAttempt? { read(attemptFile) }

    func report(on attempt: UpdateAttempt) -> UpdateReport.Outcome? {
        guard let report: UpdateReport = read(reportFile), report.attempt == attempt.id else { return nil }
        return report.outcome
    }

    func write(_ attempt: UpdateAttempt) throws { try write(attempt, to: attemptFile) }
    func write(_ report: UpdateReport) throws { try write(report, to: reportFile) }

    func clear() {
        try? FileManager.default.removeItem(at: attemptFile)
        clearReport()
    }

    func clearReport() { try? FileManager.default.removeItem(at: reportFile) }

    private func read<Value: Decodable>(_ file: URL) -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func write(_ value: some Encodable, to file: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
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
    private var launched = false
    private var reported = false

    private init(records: UpdateRecords, attempt: UpdateAttempt) {
        self.records = records
        self.attempt = attempt
    }

    /// At launch, before anything else. Returns the attempt this copy has to answer for, if
    /// it was just installed.
    static func begin(records: UpdateRecords = .standard, app: URL = Bundle.main.bundleURL,
                      defaults: UserDefaults = .standard,
                      isWatched: (UpdateAttempt) -> Bool = { UpdateWatcher.isRunning($0) }) -> UpdateArrival? {
        guard let attempt = records.attempt, attempt.app == app.path else { return nil }
        let program = ProgramFile(of: app)
        if let program, program == attempt.new.program { return UpdateArrival(records: records, attempt: attempt) }
        // Another copy than the one installed. While the watcher is at work, it's left to that.
        guard !isWatched(attempt) else { return nil }
        if attempt.phase == .restoring, program == attempt.old.program, let failed = AppVersion(attempt.new.version) {
            // The watcher was ended between putting this version back and saying so.
            UpdateNotice(failed: failed).save(in: defaults)
        }
        attempt.deleteKept()
        records.clear()
        return nil
    }

    /// The app has finished starting.
    func didLaunch(proof: Duration = UpdateArrival.proof, grace: Duration = .seconds(5),
                   lasting: URL = UpdateWatcher.lastingFolder,
                   isWatched: @escaping (UpdateAttempt) -> Bool = { UpdateWatcher.isRunning($0) }) {
        launched = true
        Task {
            // On the main thread, so this only goes on if that still answers.
            try? await Task.sleep(for: proof)
            report(.started)
            // One from a time it couldn't be put back; no longer needed. (An app in there can't
            // update itself, so this isn't it.)
            try? FileManager.default.removeItem(at: lasting)
            try? await Task.sleep(for: grace)
            // The watcher tidies up. Without one (it was ended, or the app was quit before the
            // restart and opened by hand), this does.
            guard records.attempt?.id == attempt.id, !isWatched(attempt) else { return }
            attempt.deleteKept()
            records.clear()
        }
    }

    /// The app is quitting in an orderly way: not a failure.
    func willQuit() { report(launched ? .quit : .gaveWay) }

    private func report(_ outcome: UpdateReport.Outcome) {
        guard !reported else { return }
        reported = true
        do {
            try records.write(UpdateReport(attempt: attempt.id, outcome: outcome))
            log.info("the update's start: \(outcome.rawValue, privacy: .public)")
        } catch {
            log.error("couldn't note the update's start: \(error.localizedDescription, privacy: .public)")
        }
    }
}
