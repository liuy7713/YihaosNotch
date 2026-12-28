import Foundation
import Testing
@testable import YihaosNotch

/// Another program gets a limited time, whatever keeps it: itself, or its output. Plain shells
/// and sleeps stand in. Limits are generous, for a busy machine: the programs would take ten minutes.
struct CommandTests {
    private func shell(_ script: String, deadline: Double = 300) async throws(Command.Failure) -> Data {
        try await Command.run(URL(fileURLWithPath: "/bin/sh"), ["-c", script], deadline: deadline)
    }

    /// Byte for byte, also nothing at all, and more than a pipe holds.
    @Test func outputIsUnchanged() async throws {
        #expect(try await shell(#"printf ' \0\377\n '"#) == Data([0x20, 0, 0xFF, 0x0A, 0x20]))
        #expect(try await shell("true").isEmpty)
        #expect(try await shell("head -c 300000 /dev/zero").count == 300_000)
    }

    @Test func eachEndingIsToldApart() async {
        await #expect(throws: Command.Failure.status(3)) { try await shell("echo output; exit 3") }
        await #expect(throws: Command.Failure.status(9)) { try await shell("kill -9 $$") }
        await #expect(throws: Command.Failure.launch) {
            try await Command.run(URL(fileURLWithPath: "/nowhere/tool"), [], deadline: 300)
        }
    }

    @Test func oneThatHangsIsEnded() async {
        let folder = OwnFolder("CommandTests")
        let note = folder.url.appendingPathComponent("pid")
        for ignoring in ["", "trap '' TERM; "] {
            let start = ContinuousClock.now
            await #expect(throws: Command.Failure.timedOut) {
                try await shell("\(ignoring)echo $$ > '\(note.path)'; exec sleep 600", deadline: 2)
            }
            #expect(ContinuousClock.now - start < .seconds(300))
            // (A very busy machine may not have got as far as the note.)
            if let text = try? String(contentsOf: note, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .newlines)) {
                #expect(kill(pid, 0) != 0)
            }
            try? FileManager.default.removeItem(at: note)
        }
    }

    /// It ended well, but something it started keeps its output open: the time still runs out,
    /// and what comes later doesn't make it a success.
    @Test func outputHeldOpenCountsToo() async throws {
        let folder = OwnFolder("CommandTests")
        let done = folder.url.appendingPathComponent("done")
        let start = ContinuousClock.now
        await #expect(throws: Command.Failure.timedOut) {
            try await shell("(while [ ! -e '\(done.path)' ]; do sleep 0.1; done) & echo early", deadline: 1)
        }
        #expect(ContinuousClock.now - start < .seconds(300))
        try Data().write(to: done)
    }

    /// What it needed goes with the result, not when its time would have been up. (Other tests
    /// open files too, so this looks for far fewer than one for each.)
    @Test func aFinishedOneKeepsNothingOpen() async throws {
        func open() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? .max }
        let before = open()
        for _ in 0..<100 { _ = try await Command.run(URL(fileURLWithPath: "/usr/bin/true"), [], deadline: 3_000) }
        #expect(try await eventually { open() < before + 50 })
    }

    @Test func cancellingIsNotATimeout() async throws {
        let folder = OwnFolder("CommandTests")
        let ready = folder.url.appendingPathComponent("ready")
        let task = Task { try await shell(": > '\(ready.path)'; exec sleep 600", deadline: 900) }
        #expect(try await eventually { FileManager.default.fileExists(atPath: ready.path) })
        task.cancel()
        await #expect(throws: Command.Failure.cancelled) { try await task.value }

        let early = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await shell("echo no")
        }
        early.cancel()
        await #expect(throws: Command.Failure.cancelled) { try await early.value }
    }
}
