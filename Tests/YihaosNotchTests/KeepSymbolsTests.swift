import Foundation
import Testing

/// scripts/lib-release.sh's keeping of a release's symbols, on small programs made here.
struct KeepSymbolsTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "Symbols-\(UUID().uuidString)")

    private func zsh(_ command: String, _ arguments: [String] = []) throws -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-c", #"source "$0"; "# + command,
                             VersionBumpTests.root.appending(path: "scripts/lib-release.sh").path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin"]
            .merging(ProcessInfo.processInfo.environment.filter { $0.key == "DEVELOPER_DIR" }) { $1 }
        process.currentDirectoryURL = folder
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let said = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return (String(decoding: said, as: UTF8.self).trimmingCharacters(in: .newlines), process.terminationStatus)
    }

    /// A program without its names and, beside it, its symbols: made in build.sh's order.
    private func build(_ name: String, adding number: Int) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "static __attribute__((noinline)) int hidden(int n) { return n * \(number); }\nint main(int c, char **v) { return hidden(c); }\n"
            .write(to: folder.appending(path: "\(name).c"), atomically: true, encoding: .utf8)
        let made = try zsh(#"set -e; clang -arch arm64 -g -c "$1.c" -o "$1.o"; clang -arch arm64 "$1.o" -o "$1"; dsymutil "$1" -o "$1.dSYM"; strip -x -no_code_signature_warning "$1"; codesign -f -s - "$1" 2>/dev/null"#, [name])
        try #require(made.status == 0, "\(made.output)")
    }

    private func keep(_ symbols: String, of program: String) throws -> (output: String, status: Int32) {
        try zsh(#"keep_symbols "$1.dSYM" "$2" kept 1.2.3-4"#, [symbols, program])
    }

    @Test func aReleasesSymbolsAreKeptAndReadItsAddresses() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try build("app", adding: 3)
        #expect(try !zsh("nm app").output.contains("hidden"))
        let (kept, status) = try keep("app", of: "app")
        #expect(status == 0)
        #expect(kept.hasPrefix("kept/1.2.3-4-") && kept.hasSuffix(".dSYM"), "\(kept)")
        let id = try zsh("build_id app").output
        #expect(id.count == 36 && kept.contains(id.prefix(8)))
        let read = try zsh(#"main="$(nm app | awk '$3 == "_main" { print $1 }')"; atos -arch arm64 -o "$1/Contents/Resources/DWARF/app" "0x$main""#, [kept])
        #expect(read.output.contains("main") && read.output.contains("app.c:2"), "\(read.output)")
    }

    /// The first may be out already, so the second doesn't take its place.
    @Test func aSecondBuildOfAVersionHasItsOwn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try build("first", adding: 3)
        try build("second", adding: 5)
        let first = try keep("first", of: "first").output, second = try keep("second", of: "second").output
        #expect(first != second)
        #expect(try keep("first", of: "first").output == first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "kept").path).count == 2)
    }

    @Test func symbolsOfAnotherBuildStopTheRelease() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try build("app", adding: 3)
        try build("other", adding: 5)
        for (symbols, program) in [("other", "app"), ("missing", "app"), ("app", "missing")] {
            let (said, status) = try keep(symbols, of: program)
            #expect(status != 0 && said.hasPrefix("error: "), "\(said)")
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "kept").path))
    }
}
