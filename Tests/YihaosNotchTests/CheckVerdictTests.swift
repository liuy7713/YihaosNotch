import Foundation
import Testing

/// scripts/lib-release.sh's check_verdict, on made-up lists of runs.
struct CheckVerdictTests {
    private static let commit = String(repeating: "a", count: 40)

    private static func run(_ id: Int, status: String = "completed", conclusion: String = "success",
                            event: String = "push", commit: String = commit) -> [String: Any] {
        ["databaseId": id, "status": status, "conclusion": conclusion, "event": event, "headSha": commit,
         "createdAt": "2027-01-01T10:0\(id):00Z"]
    }

    private func verdict(_ runs: [[String: Any]]) throws -> (output: String, status: Int32) {
        try verdict(on: String(decoding: JSONSerialization.data(withJSONObject: runs), as: UTF8.self))
    }

    private func verdict(on input: String) throws -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-c", #"source "$0"; check_verdict "$1""#,
                             VersionBumpTests.root.appending(path: "scripts/lib-release.sh").path, Self.commit]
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

    @Test func aPassedRunWillDo() throws {
        #expect(try verdict([Self.run(1)]).status == 0)
        #expect(try verdict([Self.run(1, conclusion: "failure"), Self.run(2)]).status == 0)
    }

    @Test(arguments: ["queued", "in_progress", "waiting", "pending"])
    func anUnfinishedRunWont(_ status: String) throws {
        let (said, code) = try verdict([Self.run(1, status: status, conclusion: "")])
        #expect(code != 0)
        #expect(said == "has not finished (\(status))\n")
    }

    @Test(arguments: ["failure", "cancelled", "skipped", "neutral", "timed_out"])
    func norOneThatDidntPass(_ conclusion: String) throws {
        let (said, code) = try verdict([Self.run(1, conclusion: conclusion)])
        #expect(code != 0)
        #expect(said == "did not pass (\(conclusion))\n")
    }

    /// Whichever order they come in.
    @Test func theLatestRunCounts() throws {
        let runs = [Self.run(1), Self.run(2, conclusion: "failure")]
        #expect(try verdict(runs).status != 0)
        #expect(try verdict(runs.reversed()).status != 0)
        #expect(try verdict([Self.run(1), Self.run(2, status: "in_progress", conclusion: "")]).status != 0)
    }

    @Test func onlyThisCommitsOwnRunCounts() throws {
        #expect(try verdict([]).output == "has not run for this commit\n")
        #expect(try verdict([Self.run(1, commit: String(repeating: "b", count: 40))]).status != 0)
        // It checked the branch merged into master, not the commit itself.
        #expect(try verdict([Self.run(1, event: "pull_request")]).status != 0)
    }

    @Test(arguments: ["", "not json", "{}"])
    func anAnswerThatCantBeReadWont(_ answer: String) throws {
        let (said, code) = try verdict(on: answer)
        #expect(code != 0)
        #expect(!said.isEmpty)
    }
}
