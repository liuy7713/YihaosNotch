import Foundation
import Testing
@testable import YihaosNotch

/// scripts/lib-weigh.sh, run on made-up input.
struct WeighTests {
    /// Runs `command` with the library loaded; returns what it printed and its status.
    private func zsh(_ command: String, _ arguments: [String] = [], input: String = "") throws
        -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-c", #"source "$0"; "# + command,
                             VersionBumpTests.root.appending(path: "scripts/lib-weigh.sh").path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin"]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stdout
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let said = try stdout.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return (String(decoding: said, as: UTF8.self), process.terminationStatus)
    }

    /// What's timed is the script the app installs, taken out of its source.
    @Test func theHookIsTheOneTheAppInstalls() throws {
        let source = VersionBumpTests.root.appending(path: "Sources/YihaosNotch/Features/Agents/AgentHookScript.swift")
        let (script, status) = try zsh(#"hook_script "$1""#, [source.path])
        #expect(status == 0)
        #expect(script == AgentHookScript.text)
    }

    @Test func memoryIsReadFromFootprint() throws {
        let said = """
            ======================================================================
            Yihao's Notch [812]: 64-bit    Footprint: 46137344 B (16384 bytes per page)
            ======================================================================
            """
        #expect(try zsh("footprint_mb", input: said).output == "46.1\n")
        #expect(try zsh("footprint_mb", input: "no such process\n").output == "")
    }

    @Test(arguments: [("  0:18.20\n", "18.20\n"), ("1:02:03.45\n", "3723.45\n"), ("", "")])
    func processorTimeIsReadFromPs(_ said: String, _ seconds: String) throws {
        #expect(try zsh("cpu_seconds", input: said).output == seconds)
    }

    @Test(arguments: [("30\n10\n20\n", "20\n"), ("4\n1\n3\n2\n", "2.5\n"), ("", "")])
    func theMiddleOne(_ times: String, _ middle: String) throws {
        #expect(try zsh("median", input: times).output == middle)
    }

    /// Over, or unreadable, warns; nothing fails.
    @Test(arguments: [("59.9", "60", false), ("60.0", "60", true), ("9.5", "60", false), ("100", "", false), ("", "60", true)])
    func warnsAboutItsBudget(_ value: String, _ budget: String, _ warns: Bool) throws {
        let (line, status) = try zsh(#"weigh_line Memory "$1" MB "$2""#, [value, budget])
        #expect(line.contains("warning") == warns, "\(line)")
        #expect(status == 0)
    }

    /// The budget is written twice: for the script, and for people.
    @Test func theBudgetIsTheOneInTheGuide() throws {
        let script = try String(contentsOf: VersionBumpTests.root.appending(path: "scripts/weigh.sh"), encoding: .utf8)
        let guide = try String(contentsOf: VersionBumpTests.root.appending(path: "docs/DEVELOPMENT.md"), encoding: .utf8)
        for (name, row) in [("PROGRAM_MB", "| Program | under N MB |"), ("DOWNLOAD_MB", "| Download | under N MB |"),
                            ("IDLE_CPU", "nothing going on | under N% of one core |"),
                            ("MEMORY_MB", "closed for a minute | under N MB |"), ("HOOK_MS", "each time it runs | under N ms |")] {
            let line = try #require(script.split(separator: "\n").first { $0.hasPrefix(name + "=") })
            let value = line.dropFirst(name.count + 1)
            #expect(guide.contains(row.replacing("N", with: value)), "\(name)")
        }
    }
}
