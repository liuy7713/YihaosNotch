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
        case download, checksum, mount, noApp, signature, notNewer, notWritable, appManagement, swap
        /// The new version is for a later macOS (this one), another processor, or doesn't say.
        case needsSystem(String), otherProcessor, unknownSystem
        /// The new version couldn't be put in place and the old one couldn't be put
        /// back either; it's kept at this path.
        case stranded(String)

        /// Downloading it by hand may still work: not when it wouldn't run anyway.
        var downloadMayHelp: Bool {
            switch self {
            case .needsSystem, .otherProcessor, .unknownSystem: false
            default: true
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
            case .notWritable: "The app's folder can't be changed from this account."
            case .appManagement: "macOS stopped the app from replacing itself (App Management)."
            case .swap: "The new version couldn't be put in place."
            case .stranded(let path): "The update failed and the previous version couldn't be put back. It's kept at \(path)."
            }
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
    static func canReplace(_ target: URL = Bundle.main.bundleURL) -> Bool {
        let path = target.path
        let folder = target.deletingLastPathComponent().path
        guard !path.contains("/AppTranslocation/"), !WelcomePermissions.isDiskImagePath(path),
              access(folder, W_OK) == 0, access(path, W_OK) == 0,
              let owner = (try? FileManager.default.attributesOfItem(atPath: path))?[.ownerAccountID] as? NSNumber,
              owner.uint32Value == getuid()
        else { return false }
        return true
    }

    /// Downloads, verifies and puts in place the image at `url`, replacing the app at
    /// `target`. `sha256` (hex) is checked before the image is even opened. Doesn't
    /// relaunch.
    ///
    /// Nothing is ever written inside the live bundle: the new copy is made and
    /// checked in a staging folder on the same volume, then the two bundles trade
    /// places in one atomic exchange (see `putInPlace`).
    static func install(from url: URL, sha256: String?, replacing target: URL = Bundle.main.bundleURL) async throws {
        guard canReplace(target) else { throw Failure.notWritable }
        let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: target, create: true)
        // Kept when it holds the only copy of the old app.
        var keepStaging = false
        defer { if !keepStaging { try? FileManager.default.removeItem(at: staging) } }

        let image = try await download(url, into: staging)
        if let sha256 {
            let actual = try SHA256.hash(data: Data(contentsOf: image)).map { String(format: "%02x", $0) }.joined()
            guard actual == sha256.lowercased() else {
                log.error("checksum mismatch")
                throw Failure.checksum
            }
        }

        let new = staging.appendingPathComponent("new").appendingPathComponent(appName)
        let mount = try attach(image, under: staging)
        do {
            let candidate = mount.appendingPathComponent(appName)
            guard FileManager.default.fileExists(atPath: candidate.path) else { throw Failure.noApp }
            try run("/usr/bin/ditto", [candidate.path, new.path])
        } catch {
            detach(mount)
            throw error
        }
        detach(mount)
        // The copy is what gets installed, so it's the copy that's checked.
        try verify(new, newerThan: target)

        do {
            try putInPlace(new, at: target, backup: staging.appendingPathComponent("old"))
        } catch Failure.stranded(let path) {
            keepStaging = true
            log.fault("the previous version is kept at \(path, privacy: .public)")
            throw Failure.stranded(path)
        }
        LSRegisterURL(target as CFURL, true)
        log.info("installed the update over \(target.path, privacy: .public)")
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
    /// up at `new`'s path, to be cleaned up with the staging folder). Where the
    /// volume can't exchange, the old bundle is moved into `backup` first; if the new
    /// one then can't take its place and the old one can't go back either, it stays
    /// in `backup` and the failure says where.
    static func putInPlace(_ new: URL, at target: URL, backup: URL, moves: Moves = .live) throws {
        do {
            try moves.exchange(new, target)
            return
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
            throw Failure.download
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

    /// Mounts read-only, out of sight (no Finder window or desktop icon).
    private static func attach(_ image: URL, under work: URL) throws -> URL {
        let mounts = work.appendingPathComponent("mount")
        try FileManager.default.createDirectory(at: mounts, withIntermediateDirectories: true)
        let output: Data
        do {
            output = try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen",
                                                  "-mountrandom", mounts.path, "-plist", image.path])
        } catch {
            throw Failure.mount
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let path = entities.compactMap({ $0["mount-point"] as? String }).first
        else { throw Failure.mount }
        return URL(fileURLWithPath: path)
    }

    private static func detach(_ mount: URL) {
        if (try? run("/usr/bin/hdiutil", ["detach", mount.path, "-quiet"])) == nil {
            _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force", "-quiet"])
        }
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

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            log.error("\(tool, privacy: .public) exited with \(process.terminationStatus)")
            throw Failure.swap
        }
        return data
    }
}
