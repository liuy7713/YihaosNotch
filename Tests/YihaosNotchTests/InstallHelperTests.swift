import Foundation
import Testing

/// scripts/lib-install.sh's swap_in_app, run on stand-in apps (folders holding a
/// version file) in a temporary folder.
struct InstallHelperTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Install-\(UUID().uuidString)")
    private var target: URL { folder.appendingPathComponent("App.app") }
    private var previous: URL { folder.appendingPathComponent(".App.app.previous") }
    private var staged: URL { folder.appendingPathComponent(".App.app.installing") }

    private func app(_ url: URL, _ version: String) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(version.utf8).write(to: url.appendingPathComponent("version"))
    }

    private func version(_ url: URL) -> String? {
        (try? Data(contentsOf: url.appendingPathComponent("version"))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Runs swap_in_app; returns its exit status.
    private func swap() throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", #"source "$1"; swap_in_app "$2" "$3""#, "zsh",
                             VersionBumpTests.root.appendingPathComponent("scripts/lib-install.sh").path,
                             staged.path, target.path]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func replacesTheInstalledCopy() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try app(target, "old")
        try app(staged, "new")
        #expect(try swap() == 0)
        #expect(version(target) == "new")
        #expect(!FileManager.default.fileExists(atPath: previous.path))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    /// An earlier install stopped with the old copy moved aside and nothing in place.
    @Test func anInterruptedInstallIsFinished() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try app(previous, "old")
        try app(staged, "new")
        #expect(try swap() == 0)
        #expect(version(target) == "new")
        #expect(!FileManager.default.fileExists(atPath: previous.path))
    }

    /// The same, and the new copy can't be put in place (it's missing): the old one is
    /// back where it belongs.
    @Test func anInterruptedInstallThatFailsAgainKeepsTheOldCopy() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try app(previous, "old")
        #expect(try swap() != 0)
        #expect(version(target) == "old")
    }

    @Test func aFailedPlacementPutsTheInstalledCopyBack() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try app(target, "old")
        #expect(try swap() != 0)
        #expect(version(target) == "old")
        #expect(!FileManager.default.fileExists(atPath: previous.path))
    }
}
