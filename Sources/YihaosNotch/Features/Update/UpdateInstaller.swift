import AppKit
import CryptoKit
import Foundation
import os
import Security

private let log = Logger(subsystem: "com.yihao.YihaosNotch", category: "Updater")

/// Installs a new version over the running app: downloads the disk image, checks it
/// against the release's checksum, and only swaps in an app signed by the same
/// certificate as this one. A copy the app fetches itself isn't quarantined, so
/// macOS doesn't ask to Open Anyway again.
enum UpdateInstaller {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case download, checksum, mount, noApp, signature, notNewer, appManagement, swap
        /// One of macOS's own tools didn't finish in time, or the disk is full.
        case tooSlow, noSpace
        /// This copy can't replace itself: its folder can't be changed, or it was opened from
        /// the disk image or a download macOS has moved aside.
        case notWritable, notInstalled
        /// The new version is for a later macOS (this one), another processor, or doesn't say.
        case needsSystem(String), otherProcessor, unknownSystem
        /// The new version couldn't be put in place and the old one couldn't be put
        /// back either; it's kept at this path.
        case stranded(String)
        /// Anything else; what it was is in the log.
        case unexpected

        /// It's the release that's no good on this Mac, so trying it again won't help.
        var isAboutTheRelease: Bool {
            switch self {
            case .noApp, .signature, .notNewer, .needsSystem, .otherProcessor, .unknownSystem: true
            default: false
            }
        }

        var description: String {
            switch self {
            case .download: "The download didn't finish."
            case .checksum: "The download didn't match the release."
            case .mount: "The disk image couldn't be opened."
            case .noApp: "The disk image doesn't contain the app."
            case .signature: "The new version isn't signed by the same developer."
            case .notNewer: "The download isn't newer than this version."
            case .needsSystem(let version): "The new version needs macOS \(version)."
            case .otherProcessor: "The new version doesn't run on this Mac's processor."
            case .unknownSystem: "The new version doesn't say which macOS it needs."
            case .tooSlow: "macOS took too long to open the download."
            case .noSpace: "There isn't enough free space on this Mac."
            case .notWritable: "The app's folder can't be changed from this account."
            case .notInstalled: "Drag the app to Applications and open it there. Then it can update itself."
            case .appManagement: "macOS stopped the app from replacing itself. Allow it under App Management, then try again."
            case .swap: "The new version couldn't be put in place."
            case .stranded(let path): "The update failed and the previous version couldn't be put back. It's kept at \(path)."
            case .unexpected: "Something went wrong while updating."
            }
        }

        /// What to tell the user about `error`, whatever threw it.
        init(_ error: Error) {
            self = if let failure = error as? Failure {
                failure
            } else if Self.isFullDisk(error as NSError) {
                .noSpace
            } else {
                .unexpected
            }
        }

        private static func isFullDisk(_ error: NSError) -> Bool {
            if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
            if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
            return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isFullDisk) ?? false
        }
    }

    static let appName = "Yihao's Notch.app"
    /// Far above the ~2 MB image, but stops a runaway download.
    private static let maximumBytes: Int64 = 100_000_000

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }()

    /// Whether this copy can replace itself: not run from a disk image or a translocated
    /// download, in a folder this account can change, and owned by this user. When it
    /// can't, the download page is the way to update.
    static func canReplace(_ target: URL = Bundle.main.bundleURL) -> Bool { obstacle(target) == nil }

    /// Why it can't; nil if it can.
    static func obstacle(_ target: URL = Bundle.main.bundleURL) -> Failure? {
        let path = target.path
        let folder = target.deletingLastPathComponent().path
        if WelcomePermissions.isDiskImagePath(path) { return .notInstalled }
        // A previous version that couldn't be put back: it belongs in Applications.
        if folder == UpdateWatcher.lastingFolder.path { return .notInstalled }
        guard access(folder, W_OK) == 0, access(path, W_OK) == 0,
              let owner = (try? FileManager.default.attributesOfItem(atPath: path))?[.ownerAccountID] as? NSNumber,
              owner.uint32Value == getuid()
        else { return .notWritable }
        return nil
    }

    /// Downloads, verifies and puts in place the image at `url`, replacing the app at
    /// `target`. `sha256` (hex) is checked before the image is even opened. Doesn't
    /// relaunch. Returns what the watcher of the restart needs, the previous version included.
    ///
    /// Nothing is ever written inside the live bundle: the new copy is made and
    /// checked in a folder on the same volume, then the two bundles trade
    /// places in one atomic exchange (see `putInPlace`).
    static func install(from url: URL, sha256: String?, replacing target: URL = Bundle.main.bundleURL,
                        records: UpdateRecords = .standard) async throws -> UpdateAttempt {
        if let obstacle = obstacle(target) { throw obstacle }
        // Apart from the download and the mounted image, as it stays until the new version has
        // started. In the system's temporary folder, which macOS clears itself if need be.
        let kept = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: target, create: true)
        var isNeeded = false
        defer { if !isNeeded { try? FileManager.default.removeItem(at: kept) } }
        let new = kept.appendingPathComponent(appName)
        try await fetch(url, sha256: sha256, for: target, to: new)
        // The copy is what gets installed, so it's the copy that's checked.
        try verify(new, newerThan: target)
        try Task.checkCancellation()
        let attempt: UpdateAttempt
        do {
            attempt = try place(new, at: target, in: kept, records: records)
        } catch {
            // Still in there: the only copy of the previous version.
            if case Failure.stranded(let path) = error, path.hasPrefix(kept.path + "/") { isNeeded = true }
            throw error
        }
        isNeeded = true
        LSRegisterURL(target as CFURL, true)
        log.info("installed the update over \(target.path, privacy: .public)")
        return attempt
    }

    /// Exchanges the two versions, with a record of it made before and completed after. If that
    /// fails, nothing has changed and there's no record; or it throws `stranded`.
    static func place(_ new: URL, at target: URL, in kept: URL, records: UpdateRecords, moves: Moves = .live,
                      lasting: URL = UpdateWatcher.lastingFolder) throws -> UpdateAttempt {
        guard let ours = copy(at: target), let theirs = copy(at: new) else { throw Failure.unexpected }
        if let earlier = records.attempt, earlier.app == target.path, !UpdateWatcher.isRunning(earlier) { earlier.deleteKept() }
        var attempt = UpdateAttempt(old: ours, new: theirs, app: target.path, folder: kept.path, previous: new.path)
        try Data().write(to: attempt.keepsake)
        try records.write(attempt)
        do {
            attempt.previous = try putInPlace(new, at: target, backup: kept.appendingPathComponent("old"), moves: moves).path
        } catch {
            records.clear()
            guard case Failure.stranded(let path) = error else { throw error }
            let place = (try? keepForGood(URL(fileURLWithPath: path), in: lasting))?.path ?? path
            log.fault("the previous version is kept at \(place, privacy: .public)")
            throw Failure.stranded(place)
        }
        attempt.phase = .placed
        // (If this fails, the watcher's start tries again.)
        try? records.write(attempt)
        return attempt
    }

    private static func copy(at bundle: URL) -> UpdateAttempt.Copy? {
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        guard let version = info?["CFBundleShortVersionString"] as? String,
              let build = SingleInstance.build(at: bundle), let program = ProgramFile(of: bundle) else { return nil }
        return UpdateAttempt.Copy(version: version, build: build, program: program)
    }

    /// Moves a previous version that couldn't be put back out of the temporary folder, to where
    /// it stays and can be found. Returns the place.
    static func keepForGood(_ previous: URL, in folder: URL = UpdateWatcher.lastingFolder) throws -> URL {
        let place = folder.appendingPathComponent(appName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // (Copies where the folder is on another volume.) One from an earlier time goes only
        // once this one is there.
        let arriving = folder.appendingPathComponent("\(UUID().uuidString).app")
        do {
            try FileManager.default.moveItem(at: previous, to: arriving)
        } catch {
            try? FileManager.default.removeItem(at: arriving)
            throw error
        }
        try? FileManager.default.removeItem(at: place)
        do {
            try FileManager.default.moveItem(at: arriving, to: place)
        } catch {
            // The earlier one can't be removed: this one runs under the other name as well.
            return arriving
        }
        return place
    }

    /// Downloads the image and copies the app out of it to `new`.
    private static func fetch(_ url: URL, sha256: String?, for target: URL, to new: URL) async throws {
        let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: target, create: true)
        let mounts = staging.appendingPathComponent("mount")
        // Not deleted while the image may still be mounted in it: macOS clears the temporary
        // folder later.
        var stillMounted = false
        defer { if !stillMounted { try? FileManager.default.removeItem(at: staging) } }

        let image = try await download(url, into: staging)
        if let sha256 {
            let actual = try SHA256.hash(data: Data(contentsOf: image)).map { String(format: "%02x", $0) }.joined()
            guard actual == sha256.lowercased() else {
                log.error("checksum mismatch")
                throw Failure.checksum
            }
        }

        try await unpack(image, to: new, mounts: mounts, stillMounted: &stillMounted)
    }

    /// The file operations `putInPlace` uses, replaceable in tests.
    struct Moves {
        /// Swaps two items in one step (`renamex_np` with `RENAME_SWAP`). Throws
        /// `Unsupported` when the volume can't, and anything else when it failed
        /// without changing either.
        var exchange: (URL, URL) throws -> Void
        var rename: (URL, URL) throws -> Void

        struct Unsupported: Error {}

        static var live: Moves { Moves(
            exchange: { a, b in
                guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) != 0 else { return }
                let code = errno
                if code == ENOTSUP || code == EINVAL { throw Unsupported() }
                log.error("exchange failed: errno \(code)")
                throw code == EPERM ? Failure.appManagement : Failure.swap
            },
            rename: { source, destination in try move(source, to: destination) }) }
    }

    /// Puts the verified bundle `new` at `target`. Normally one atomic exchange, so
    /// `target` is never missing and a failure changes nothing (the old bundle ends
    /// up at `new`'s path). Where the volume can't exchange, the old bundle is moved
    /// into `backup` first; if the new
    /// one then can't take its place and the old one can't go back either, it stays
    /// in `backup` and the failure says where. Returns where the old bundle is.
    static func putInPlace(_ new: URL, at target: URL, backup: URL, moves: Moves = .live) throws -> URL {
        do {
            try moves.exchange(new, target)
            return new
        } catch is Moves.Unsupported {
            log.info("the volume can't exchange; moving instead")
        }
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let aside = backup.appendingPathComponent(target.lastPathComponent)
        try moves.rename(target, aside)
        do {
            try moves.rename(new, target)
        } catch {
            do {
                try moves.rename(aside, target)
            } catch {
                throw Failure.stranded(aside.path)
            }
            throw error
        }
        return aside
    }

    private static func download(_ url: URL, into folder: URL) async throws -> URL {
        let destination = folder.appendingPathComponent("update.dmg")
        do {
            let (bytes, response) = try await session.bytes(from: url)
            do {
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw Failure.download }
                let size = try await save(bytes, expectedLength: response.expectedContentLength,
                                          to: destination, limit: maximumBytes)
                log.info("downloaded \(size) bytes")
            } catch {
                bytes.task.cancel()
                throw error
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            log.error("download failed: \(error.localizedDescription, privacy: .public)")
            throw Failure(error) == .noSpace ? Failure.noSpace : Failure.download
        }
        return destination
    }

    /// Writes `bytes` to `destination` as they arrive, giving up as soon as more than
    /// `limit` have come (or are announced), whether or not the length was given.
    /// Returns how many were written; an empty download is a failure.
    static func save<Bytes: AsyncSequence>(_ bytes: Bytes, expectedLength: Int64, to destination: URL,
                                           limit: Int64) async throws -> Int64 where Bytes.Element == UInt8 {
        guard expectedLength <= limit else { throw Failure.download }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw Failure.download }
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        let chunk = 1 << 16
        var buffer = Data(capacity: chunk)
        var total: Int64 = 0
        for try await byte in bytes {
            total += 1
            guard total <= limit else { throw Failure.download }
            buffer.append(byte)
            if buffer.count >= chunk {
                try file.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try file.write(contentsOf: buffer)
        guard total > 0 else { throw Failure.download }
        return total
    }

    /// The image was still being opened when time ran out or the task was cancelled, so it may
    /// yet appear.
    struct CutShort: Error, Equatable {
        var isCancelled = false
    }

    /// The programs the image needs, and what's mounted; replaceable in tests.
    struct Tools: Sendable {
        var run: @Sendable (_ tool: String, _ arguments: [String], _ deadline: Double) async throws(Command.Failure) -> Data
        /// Where disk images are mounted inside a folder; nil if that can't be told.
        var mounted: @Sendable (URL) -> [String]?
        /// Before the image is tried again.
        var pause: Duration = .seconds(1)

        static let live = Tools(
            run: { tool, arguments, deadline async throws(Command.Failure) in
                do throws(Command.Failure) {
                    return try await Command.run(URL(fileURLWithPath: tool), arguments, deadline: deadline)
                } catch {
                    log.error("\(tool, privacy: .public) \(arguments.first ?? "", privacy: .public): \(String(describing: error), privacy: .public)")
                    throw error
                }
            },
            mounted: { mountPoints(under: $0) })
    }

    /// In seconds: opening the image, copying the app out, and ejecting (all of it).
    static let attachLimit: Double = 120
    static let copyLimit: Double = 120
    static let ejectLimit: Double = 30

    /// Copies the app out of the image, which is ejected however that ends. `stillMounted` is
    /// false afterwards only if nothing is mounted in `mounts` any more, nor may yet be.
    static func unpack(_ image: URL, to new: URL, mounts: URL, tools: Tools = .live, limit: Double = ejectLimit,
                       stillMounted: inout Bool) async throws {
        try FileManager.default.createDirectory(at: mounts, withIntermediateDirectories: true)
        stillMounted = true
        do {
            try await copyApp(from: image, to: new, mounts: mounts, tools: tools)
        } catch let cut as CutShort {
            stillMounted = await !eject(under: mounts, mayAppear: true, tools: tools, limit: limit)
            throw cut.isCancelled ? CancellationError() : Failure.tooSlow
        } catch {
            stillMounted = await !eject(under: mounts, tools: tools, limit: limit)
            throw error
        }
        stillMounted = await !eject(under: mounts, tools: tools, limit: limit)
    }

    /// Mounts the image read-only and out of sight (no Finder window or desktop icon) in
    /// `mounts`, and copies the app out of it. The caller ejects it, however this ends.
    static func copyApp(from image: URL, to new: URL, mounts: URL, tools: Tools = .live) async throws {
        let output = try await attach(image, in: mounts, tools: tools)
        guard let plist = try? PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let path = entities.compactMap({ $0["mount-point"] as? String }).first
        else { throw Failure.mount }
        let candidate = URL(fileURLWithPath: path).appendingPathComponent(appName)
        guard FileManager.default.fileExists(atPath: candidate.path) else { throw Failure.noApp }
        do {
            _ = try await tools.run("/usr/bin/ditto", [candidate.path, new.path], copyLimit)
        } catch .timedOut {
            throw Failure.tooSlow
        } catch .cancelled {
            throw CancellationError()
        } catch {
            throw Failure.swap
        }
    }

    /// macOS sometimes says "Resource temporarily unavailable" and opens the image a moment
    /// later, so it's asked up to three times, in `attachLimit` altogether.
    private static func attach(_ image: URL, in mounts: URL, tools: Tools) async throws -> Data {
        let clock = ContinuousClock()
        let start = clock.now
        for attempt in 1...3 {
            if attempt > 1 { try await Task.sleep(for: tools.pause) }
            do {
                return try await tools.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen",
                                                                "-mountrandom", mounts.path, "-plist", image.path],
                                           max(1, attachLimit - (clock.now - start) / .seconds(1)))
            } catch .timedOut {
                throw CutShort()
            } catch .cancelled {
                throw CutShort(isCancelled: true)
            } catch .status {
                continue
            } catch {
                break
            }
        }
        throw Failure.mount
    }

    /// Ejects whatever is mounted inside `mounts`, and nothing else, by force if need be.
    /// `mayAppear`: opening the image was cut short, so it's given a few seconds to turn up.
    /// False if something is still mounted when `limit` is up, or may be.
    ///
    /// In a task of its own, so that it's also done, within its limit, for one that was cancelled.
    static func eject(under mounts: URL, mayAppear: Bool = false, tools: Tools = .live,
                      limit: Double = ejectLimit) async -> Bool {
        await Task { await ejectNow(under: mounts, mayAppear: mayAppear, tools: tools, limit: limit) }.value
    }

    private static func ejectNow(under mounts: URL, mayAppear: Bool, tools: Tools, limit: Double) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + .seconds(limit)
        var left: Double { max(0, clock.now.duration(to: end) / .seconds(1)) }
        if mayAppear {
            let wait = limit / 5
            while (tools.mounted(mounts) ?? []).isEmpty {
                guard left > limit - wait else {
                    log.error("the disk image may yet be mounted; its folder is left alone")
                    return false
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        for options in [["-quiet"], ["-force", "-quiet"]] {
            for path in tools.mounted(mounts) ?? [] {
                // A gentle try leaves time for the forced one; ending a tool takes time too.
                let time = min(left, limit / 2) - Command.killGrace
                guard time > 0 else { break }
                _ = try? await tools.run("/usr/bin/hdiutil", ["detach", path] + options, time)
            }
        }
        let isGone = tools.mounted(mounts)?.isEmpty ?? false
        if !isGone { log.error("the disk image may still be mounted; its folder is left alone") }
        return isGone
    }

    /// Asks the kernel, without touching the volumes themselves: one that hangs would hang this.
    /// Nil if it doesn't say, or not all of it. `list` is `getfsstat`, but in tests.
    static func mountPoints(under folder: URL, list: (UnsafeMutablePointer<statfs>?, Int32) -> Int32 = {
        getfsstat($0, $1, MNT_NOWAIT)
    }) -> [String]? {
        guard let real = realpath(folder.path, nil) else { return nil }
        defer { free(real) }
        let prefix = String(cString: real) + "/"
        let count = list(nil, 0)
        guard count > 0 else { return nil }
        // A few more, for any mounted between the two calls. All of them used: there may be others.
        var volumes = Array(repeating: statfs(), count: Int(count) + 8)
        let found = list(&volumes, Int32(volumes.count * MemoryLayout<statfs>.stride))
        guard found > 0, found < volumes.count else { return nil }
        return volumes.prefix(Int(found)).map { volume in
            withUnsafeBytes(of: volume.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }.filter { $0.hasPrefix(prefix) }
    }

    /// The candidate must carry this app's identifier, satisfy this app's own
    /// designated requirement (the same signing certificate), be a newer build, and run on
    /// this Mac.
    /// An ad-hoc signed development build has no certificate to match, so it can
    /// never install an update.
    static func verify(_ candidate: URL, newerThan target: URL) throws {
        var running: SecCode?
        var me: SecStaticCode?
        var requirement: SecRequirement?
        var code: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &me) == errSecSuccess, let me,
              SecCodeCopyDesignatedRequirement(me, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(candidate as CFURL, [], &code) == errSecSuccess, let code
        else { throw Failure.signature }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            log.error("signature check failed: \(status)")
            throw Failure.signature
        }
        guard Bundle(url: candidate)?.bundleIdentifier == Bundle.main.bundleIdentifier,
              let new = SingleInstance.build(at: candidate),
              new > (SingleInstance.build(at: target) ?? 0)
        else { throw Failure.notNewer }
        try checkRuns(candidate)
    }

    /// The candidate must run on this Mac: replaced by one that doesn't, the app wouldn't open
    /// again. One that doesn't say is turned down too. `system` and `canRun` are for tests.
    static func checkRuns(_ candidate: URL,
                          system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                          canRun: (cpu_type_t) -> Bool = { CFBundleIsArchitectureLoadable($0) }) throws {
        let info = NSDictionary(contentsOf: candidate.appendingPathComponent("Contents/Info.plist"))
        let parts = (info?["LSMinimumSystemVersion"] as? String)?.split(separator: ".", omittingEmptySubsequences: false) ?? []
        var needed = parts.compactMap { $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        guard (1...3).contains(parts.count), needed.count == parts.count else { throw Failure.unknownSystem }
        needed += [0, 0]
        let has = [system.majorVersion, system.minorVersion, system.patchVersion]
        guard !has.lexicographicallyPrecedes(needed.prefix(3)) else {
            log.error("the new version needs macOS \(needed.prefix(3), privacy: .public)")
            // "26" rather than "26.0".
            while needed.count > 1, needed.last == 0 { needed.removeLast() }
            throw Failure.needsSystem(needed.map(String.init).joined(separator: "."))
        }
        let processors = Bundle(url: candidate)?.executableArchitectures ?? []
        guard processors.contains(where: { canRun(cpu_type_t($0.intValue)) }) else { throw Failure.otherProcessor }
    }

    /// A plain rename. EPERM is App Management refusing; anything else is a
    /// permissions or disk problem.
    private static func move(_ source: URL, to destination: URL) throws {
        guard rename(source.path, destination.path) != 0 else { return }
        let code = errno
        log.error("rename failed: errno \(code)")
        throw code == EPERM ? Failure.appManagement : Failure.swap
    }
}
