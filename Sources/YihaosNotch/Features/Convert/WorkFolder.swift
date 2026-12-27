import Foundation

/// Folders in the temporary folder that copies of people's files pass through. Each goes as
/// soon as it's done with; if the app quit first, as it quits; and if it crashed or was
/// killed, at the next launch.
struct WorkFolder: Sendable {
    static let ask = WorkFolder(prefix: "YihaosNotch-ask-")
    static let convert = WorkFolder(prefix: "YihaosNotch-Convert-")

    /// Nothing of ours takes this long, so what hasn't changed for longer has been left behind,
    /// where nothing better says so.
    static let old: TimeInterval = 24 * 60 * 60

    let prefix: String

    /// Named after this process, so that another copy of the app can tell it's in use.
    func url(in parent: URL = FileManager.default.temporaryDirectory, process: Int32 = getpid()) -> URL {
        parent.appendingPathComponent("\(prefix)\(process)-\(UUID().uuidString)", isDirectory: true)
    }

    func make(in parent: URL = FileManager.default.temporaryDirectory, process: Int32 = getpid()) throws -> URL {
        let folder = url(in: parent, process: process)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Removes those of copies that aren't running any more.
    @concurrent
    func sweep(_ parent: URL = FileManager.default.temporaryDirectory, now: Date = .now) async {
        remove(in: parent) { folder, process in
            // Up to 1.16.0 conversions' didn't say whose they were.
            guard let process else { return Self.isUnchanged(folder, since: now.addingTimeInterval(-Self.old)) }
            return !Self.isRunning(process)
        }
    }

    /// Removes this copy's own, as it quits.
    func removeOwn(in parent: URL = FileManager.default.temporaryDirectory) {
        remove(in: parent) { _, process in process == getpid() }
    }

    /// Only folders, with exactly the names given here. A link in one goes without what it
    /// leads to.
    private func remove(in parent: URL, where isOver: (URL, Int32?) -> Bool) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            let rest = String(name.dropFirst(prefix.count))
            var process: Int32?
            if UUID(uuidString: rest) == nil {
                let number = rest.prefix { $0 != "-" }
                guard let found = Int32(number), found > 0, String(found) == number,
                      UUID(uuidString: String(rest.dropFirst(number.count + 1))) != nil else { continue }
                process = found
            }
            let folder = parent.appendingPathComponent(name, isDirectory: true)
            guard let info = Self.info(folder), info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
                  isOver(folder, process) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Also for a process of someone else's that has taken the number since: then what's left
    /// waits for another launch.
    static func isRunning(_ process: Int32) -> Bool { kill(process, 0) == 0 || errno != ESRCH }

    /// The item itself, not what a link leads to.
    static func info(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    /// Whether nothing in it, nor itself, has been written since `date`. False if that can't be told.
    static func isUnchanged(_ url: URL, since date: Date) -> Bool {
        func isOlder(_ url: URL) -> Bool {
            guard let written = info(url)?.st_mtimespec else { return false }
            return Double(written.tv_sec) + Double(written.tv_nsec) / 1e9 <= date.timeIntervalSince1970
        }
        guard let info = info(url), isOlder(url) else { return false }
        guard info.st_mode & S_IFMT == S_IFDIR else { return true }
        var isReadable = true
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, errorHandler: { _, _ in
            isReadable = false
            return false
        }) else { return false }
        for case let item as URL in items where !isOlder(item) { return false }
        return isReadable
    }
}

extension ConvertService {
    /// The app is quitting: the conversion stops, so that it makes nothing more in its folder.
    /// Not one that another app may be doing. The script it runs carries on without this app,
    /// and closes the copy, and that app if it was opened for this; cut off, they'd stay open.
    func quitting() {
        guard case .converting(let target, _, _, _) = phase, !Self.mayNeedApp(files, for: target) else { return }
        job?.cancel()
    }

    nonisolated static func mayNeedApp(_ files: [URL], for target: ConvertTarget) -> Bool {
        files.contains { ConvertCatalog.app(for: $0, to: target, useWord: true) != nil }
    }
}
