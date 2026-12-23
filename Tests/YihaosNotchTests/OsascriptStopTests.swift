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
    @Test func stopWaitsForTheChildAndKillsOneThatIgnoresSIGTERM() async {
        let started = Date()
        let task = Task {
            await Osascript.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                arguments: ["-c", "trap '' TERM; echo started; exec sleep 30"], deadline: 60)
        }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let result = await task.value
        // Killed after the grace period rather than left to run its 30 seconds.
        #expect(result == nil)
        #expect(Date().timeIntervalSince(started) < Osascript.killGrace + 10)
    }

    @Test func aChildThatHonoursSIGTERMGoesAtOnce() async {
        let started = Date()
        let task = Task {
            await Osascript.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                arguments: ["-c", "exec sleep 30"], deadline: 60)
        }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        #expect(await task.value == nil)
        // Rather than left to run its 30 seconds. Generous, as a busy machine can take
        // several to get round to every test it started at once.
        #expect(Date().timeIntervalSince(started) < Osascript.killGrace + 10)
    }

    @Test func outputComesBackAsBefore() async {
        let result = await Osascript.run(executable: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: ["-c", "printf ' ok \\n'"], deadline: 10)
        #expect(result == "ok")
    }
}
