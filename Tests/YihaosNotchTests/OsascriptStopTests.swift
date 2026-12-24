import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import YihaosNotch

/// A stop waits for the script's process to be gone, so nothing it was sending can
/// reach (and relaunch) an app the conversion is about to quit. A plain shell stands
/// in for osascript: no Apple events.
struct OsascriptStopTests {
    /// Runs `script`, stops it once it has said it's running, and times the stop alone: a busy
    /// machine can take seconds to get round to starting it.
    private func stop(_ script: String) async -> (result: String?, seconds: TimeInterval) {
        let ready = FileManager.default.temporaryDirectory.appendingPathComponent("stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ready) }
        let task = Task {
            await Osascript.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                arguments: ["-c", script.replacing("READY", with: ": > '\(ready.path)'")], deadline: 60)
        }
        for _ in 0..<600 where !FileManager.default.fileExists(atPath: ready.path) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(FileManager.default.fileExists(atPath: ready.path))
        let started = Date()
        task.cancel()
        let result = await task.value
        return (result, Date().timeIntervalSince(started))
    }

    @Test func stopWaitsForTheChildAndKillsOneThatIgnoresSIGTERM() async {
        let (result, seconds) = await stop("trap '' TERM; READY; echo started; exec sleep 30")
        // Killed after the grace period rather than left to run its 30 seconds.
        #expect(result == nil)
        #expect(seconds < Osascript.killGrace + 10)
    }

    @Test func aChildThatHonoursSIGTERMGoesAtOnce() async {
        let (result, seconds) = await stop("READY; exec sleep 30")
        #expect(result == nil)
        // Rather than left to run its 30 seconds. Generous, for a busy machine.
        #expect(seconds < Osascript.killGrace + 10)
    }

    @Test func outputComesBackAsBefore() async {
        let result = await Osascript.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: ["-c", "printf ' ok \\n'"], deadline: 10)
        #expect(result == "ok")
    }
}
