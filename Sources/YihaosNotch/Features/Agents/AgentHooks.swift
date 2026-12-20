import Foundation

/// The hook entries in Claude Code's and Codex's own settings: adding ours, taking them
/// out again, and leaving everything else as the user has it.
///
/// Edited with jq, which keeps the file's keys in their order (Foundation's JSON doesn't).
/// A file it can't read, or whose hooks aren't laid out as documented, is left alone.
enum AgentHooks {
    /// What tells our entries from the user's.
    static let marker = "YihaosNotch/agents/hook.sh"

    enum Problem: Error, Equatable {
        /// The file isn't JSON, or not laid out as the agent documents.
        case unreadable
        case unwritable
    }

    struct Event {
        let name: String
        var matcher: String?
        /// The event can only end a wait, which the script checks for first.
        var clears = false
    }

    /// Only events every recent version knows: an unknown name could make an older one
    /// turn the whole file down.
    static func events(_ agent: CodingAgent) -> [Event] {
        switch agent {
        case .claude:
            [Event(name: "PermissionRequest"),
             Event(name: "Notification", matcher: "permission_prompt|idle_prompt|agent_needs_input|elicitation_dialog"),
             Event(name: "UserPromptSubmit", clears: true), Event(name: "PostToolUse", clears: true),
             Event(name: "PostToolUseFailure", clears: true), Event(name: "SubagentStop", clears: true),
             Event(name: "Stop", clears: true), Event(name: "SessionEnd", clears: true)]
        case .codex:
            [Event(name: "PermissionRequest"), Event(name: "UserPromptSubmit", clears: true),
             Event(name: "PostToolUse", clears: true), Event(name: "Stop", clears: true),
             Event(name: "SessionEnd", clears: true)]
        }
    }

    /// Codex has the user trust these exact words, so changing them asks again. Does
    /// nothing once the script is gone (the app deleted without disconnecting).
    static func command(_ agent: CodingAgent, clears: Bool) -> String {
        "h=\"$HOME/Library/Application Support/\(marker)\"; [ ! -x \"$h\" ] || \"$h\" \(agent.rawValue)"
            + (clears ? " clear" : "")
    }

    static func settingsFile(_ agent: CodingAgent, home: URL = .homeDirectory) -> URL {
        switch agent {
        case .claude: home.appending(path: ".claude/settings.json")
        case .codex: home.appending(path: ".codex/hooks.json")
        }
    }

    /// The agent has been used on this Mac: its folder is there.
    static func isPresent(_ agent: CodingAgent, home: URL = .homeDirectory) -> Bool {
        FileManager.default.fileExists(atPath: settingsFile(agent, home: home).deletingLastPathComponent().path)
    }

    static func isConnected(_ settings: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { groups in
            (groups as? [[String: Any]] ?? []).contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains(marker) == true }
            }
        }
    }

    static func isConnected(_ agent: CodingAgent, home: URL = .homeDirectory) -> Bool {
        (try? Data(contentsOf: settingsFile(agent, home: home))).map(isConnected) ?? false
    }

    /// Adds our entries after the user's own, replacing any of ours already there. The
    /// file as it was is kept beside it.
    static func connect(_ agent: CodingAgent, home: URL = .homeDirectory) async throws {
        let ours = Dictionary(uniqueKeysWithValues: events(agent).map { event in
            var group: [String: Any] = ["hooks": [["type": "command", "timeout": 3,
                                                   "command": command(agent, clears: event.clears)] as [String: Any]]]
            group["matcher"] = event.matcher
            return (event.name, [group])
        })
        let json = try JSONSerialization.data(withJSONObject: ours, options: [.sortedKeys, .withoutEscapingSlashes])
        try await edit(settingsFile(agent, home: home), adding: String(decoding: json, as: UTF8.self))
    }

    static func disconnect(_ agent: CodingAgent, home: URL = .homeDirectory) async throws {
        guard isConnected(agent, home: home) else { return }
        try await edit(settingsFile(agent, home: home), adding: nil)
    }

    static func backup(of file: URL) -> URL { file.appendingPathExtension("before-yihaos-notch") }

    /// Ours out, with any group or event left empty by that, then `$ours` in.
    private static let program = #"""
        def checked(t): if type == t then . else error("not laid out as documented") end;
        (. // {}) | checked("object")
        | if .hooks == null then . else [.hooks | checked("object") | .[] | checked("array") | .[] | checked("object")] as $_ | . end
        | (.hooks // {}) as $before
        | ($before | with_entries(
            (.value | length) as $groups
            | .value |= map(
                (.hooks // [] | length) as $count
                | if .hooks == null then . else .hooks |= map(select((.command? // "" | tostring | contains($marker)) | not)) end
                | select($count == 0 or (.hooks | length) > 0))
            | select($groups == 0 or (.value | length) > 0))) as $theirs
        | (reduce ($ours | to_entries[]) as $e ($theirs; .[$e.key] = (.[$e.key] // []) + $e.value)) as $after
        | if $after == {} and $before != {} then del(.hooks)
          elif $after == $before then . else .hooks = $after end
        """#

    private static func edit(_ file: URL, adding ours: String?) async throws {
        // Through a link (settings kept with other dotfiles), so the link stays one.
        let file = file.resolvingSymlinksInPath()
        let manager = FileManager.default
        let original: Data?
        if manager.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file) else { throw Problem.unreadable }
            original = data
        } else {
            original = nil
        }
        let blank = original.map { String(decoding: $0, as: UTF8.self) }?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        guard let edited = await Osascript.run(
            executable: URL(filePath: "/usr/bin/jq"),
            arguments: ["--indent", "2", "--arg", "marker", marker, "--argjson", "ours", ours ?? "{}", program]
                + (blank ? ["-n"] : [file.path]), deadline: 5),
            // One object: not nothing, and not several documents in a row.
            (try? JSONSerialization.jsonObject(with: Data(edited.utf8))) is [String: Any]
        else { throw Problem.unreadable }

        // The agent may have saved its settings meanwhile.
        guard (try? Data(contentsOf: file)) == original else { throw Problem.unwritable }
        do {
            let mode = (try? manager.attributesOfItem(atPath: file.path))?[.posixPermissions] ?? 0o600
            // Kept from before connecting: a second Connect, or Disconnect, doesn't
            // replace it with a copy that already has our entries.
            if let original, !isConnected(original) {
                try original.write(to: backup(of: file), options: .atomic)
                try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: backup(of: file).path)
            }
            try Data((edited + "\n").utf8).write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        } catch {
            throw Problem.unwritable
        }
    }
}
