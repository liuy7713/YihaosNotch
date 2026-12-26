import Foundation
import Testing

/// scripts/lib-release.sh's say in whether a release goes out, on made-up lists of runs.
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
        try zsh(#"check_verdict "$1""#, [Self.commit], input: input)
    }

    private func zsh(_ command: String, _ arguments: [String], input: String = "") throws -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-c", #"source "$0"; "# + command,
                             VersionBumpTests.root.appending(path: "scripts/lib-release.sh").path] + arguments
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

    // MARK: Publishing without it

    /// From a list of runs to the answer, as publish-release.sh goes about it.
    private func publishes(_ answer: String, without: Bool, actions: String = "") throws -> Bool {
        try zsh(#"C=0; check_verdict "$1" >/dev/null || C=$?; may_publish $C "$2" "$3""#,
                [Self.commit, String(without), actions], input: answer).status == 0
    }

    private static func answer(_ run: [String: Any]?) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: run.map { [$0] } ?? []), as: UTF8.self)
    }

    @Test(arguments: [false, true]) func passedIsPublished(_ without: Bool) throws {
        #expect(try publishes(Self.answer(Self.run(1)), without: without))
    }

    /// Whatever else GitHub has trouble with: what it did say counts.
    @Test(arguments: [false, true], ["", "operational", "major_outage"])
    func failedNeverIs(_ without: Bool, _ actions: String) throws {
        for conclusion in ["failure", "cancelled", "timed_out", "startup_failure"] {
            #expect(try !publishes(Self.answer(Self.run(1, conclusion: conclusion)), without: without, actions: actions), "\(conclusion)")
        }
    }

    @Test(arguments: [false, true], ["", "operational", "major_outage"])
    func unfinishedNeverIs(_ without: Bool, _ actions: String) throws {
        for status in ["queued", "in_progress"] {
            #expect(try !publishes(Self.answer(Self.run(1, status: status, conclusion: "")), without: without, actions: actions), "\(status)")
        }
    }

    @Test func missingIsOnlyWhileGitHubSaysItsDown() throws {
        for actions in ["degraded_performance", "partial_outage", "major_outage"] {
            #expect(try publishes("[]", without: true, actions: actions))
            #expect(try !publishes("[]", without: false, actions: actions))
        }
        for actions in ["operational", ""] { #expect(try !publishes("[]", without: true, actions: actions)) }
    }

    @Test(arguments: ["", "not json", "{}"]) func unavailableIsOnlyWhenAsked(_ answer: String) throws {
        #expect(try publishes(answer, without: true))
        #expect(try !publishes(answer, without: false))
    }

    @Test(arguments: [(#"{"components":[{"name":"Pages","status":"major_outage"},{"name":"Actions","status":"partial_outage"}]}"#, "partial_outage\n"),
                      (#"{"components":[{"name":"Actions","status":"operational"}]}"#, "operational\n"),
                      (#"{"components":[]}"#, ""), ("<html>", ""), ("", "")])
    func theStatusPageIsRead(_ page: String, _ status: String) throws {
        #expect(try zsh("actions_status", [], input: page).output == status)
    }
}
