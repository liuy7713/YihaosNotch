import Foundation

/// Runs AppleScript in an `osascript` child process, so a slow or hung player can
/// never block the UI. Automation permission is attributed to this app.
enum Osascript {
    /// Takes the scripts' place in tests, which never send an app anything: gets their arguments.
    @TaskLocal static var standIn: (@Sendable (_ arguments: [String]) async -> String?)?

    /// Returns trimmed stdout, or nil if the script fails. The child process is
    /// terminated if it runs past `deadline` seconds or the calling task is cancelled.
    /// `arguments` reach the script's `on run argv` handler, so paths never need
    /// quoting inside the script.
    static func run(_ source: String, arguments: [String] = [], deadline: Double = 5) async -> String? {
        if let standIn { return await standIn(arguments) }
        return await run(executable: URL(fileURLWithPath: "/usr/bin/osascript"),
                         arguments: ["-e", source] + arguments, deadline: deadline)
    }

    /// Runs `executable` the way `run(_:arguments:deadline:)` runs osascript. It
    /// returns only once the child has exited, so nothing it was sending is still on
    /// its way when the caller decides what to do next (see `Command.run`).
    static func run(executable: URL, arguments: [String], deadline: Double) async -> String? {
        guard let output = try? await Command.run(executable, arguments, deadline: deadline) else { return nil }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// AppleScript numbers come back in the user's locale ("12,5" in some regions).
    static func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: "."))
    }
}
