import Foundation

/// The hook entries in Claude Code's and Codex's own settings: adding ours, taking them
/// out again, and leaving everything else as the user has it.
///
/// Edited with jq, which keeps the file's keys in their order (Foundation's JSON doesn't).
/// Ours are the entries whose command is exactly one we install, nothing else: a hook of the
/// user's that merely mentions our script is theirs. A file it can't read, or whose hooks
/// aren't laid out as documented, is left alone.
enum AgentHooks {
    /// Where the script is, inside the commands.
    static let marker = "YihaosNotch/agents/hook.sh"

    enum Problem: Error, Equatable {
        /// The file isn't JSON.
        case unreadable
        /// It is, but its hooks aren't laid out as the agent documents them.
        case unexpectedLayout
        case unwritable
        /// The file is a link to something that isn't there.
        case missingTarget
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

    /// Every command we install for `agent`, exactly.
    static func commands(_ agent: CodingAgent) -> [String] {
        [command(agent, clears: false), command(agent, clears: true)]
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

    static func isConnected(_ agent: CodingAgent, settings: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return false }
        let ours = Set(commands(agent))
        return hooks.values.contains { groups in
            (groups as? [[String: Any]] ?? []).contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains { isOurs($0, ours) }
            }
        }
    }

    static func isConnected(_ agent: CodingAgent, home: URL = .homeDirectory) -> Bool {
        (try? Data(contentsOf: settingsFile(agent, home: home))).map { isConnected(agent, settings: $0) } ?? false
    }

    /// Its settings may have our entries. Also true of a file that can't be read as it is now,
    /// if it mentions the app: a slip in it, once put right, leaves the agent connected.
    static func mayBeConnected(_ agent: CodingAgent, home: URL = .homeDirectory) -> Bool {
        let file = settingsFile(agent, home: home)
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        guard let data = try? Data(contentsOf: file) else { return true }
        // Not the whole path: JSON may have its slashes as "\/".
        return data.range(of: Data("YihaosNotch".utf8)) != nil
    }

    private static func isOurs(_ handler: [String: Any], _ ours: Set<String>) -> Bool {
        handler["type"] as? String == "command" && (handler["command"] as? String).map(ours.contains) == true
    }

    /// The layout both agents document: `hooks` is an object of events, each a list of
    /// groups, each group an object with a list of handlers (objects) and maybe a matcher
    /// (text). Anything else isn't ours to rewrite. nil when it isn't JSON at all.
    static func hasExpectedLayout(_ settings: Data) -> Bool? {
        let blank = String(decoding: settings, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if blank { return true }
        guard let parsed = try? JSONSerialization.jsonObject(with: settings, options: .fragmentsAllowed) else { return nil }
        guard let root = parsed as? [String: Any] else { return false }
        guard let hooks = root["hooks"] else { return true }
        guard let events = hooks as? [String: Any] else { return false }
        return events.values.allSatisfy { groups in
            guard let groups = groups as? [Any] else { return false }
            return groups.allSatisfy { group in
                guard let group = group as? [String: Any], let handlers = group["hooks"] as? [Any],
                      group["matcher"] == nil || group["matcher"] is String
                else { return false }
                return handlers.allSatisfy { handler in
                    guard let handler = handler as? [String: Any] else { return false }
                    return handler["command"] == nil || handler["command"] is String
                }
            }
        }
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
        try await edit(settingsFile(agent, home: home), agent: agent, adding: String(decoding: json, as: UTF8.self))
    }

    static func disconnect(_ agent: CodingAgent, home: URL = .homeDirectory) async throws {
        guard isConnected(agent, home: home) else { return }
        try await edit(settingsFile(agent, home: home), agent: agent, adding: nil)
    }

    static func backup(of file: URL) -> URL { file.appendingPathExtension("before-yihaos-notch") }

    /// Ours (`$mine`, exactly) out, with any group or event left empty by that, then
    /// `$ours` in. The layout is checked before this runs.
    private static let program = #"""
        def mine: .type == "command" and (.command as $command | $mine | index([$command]) != null);
        (. // {})
        | (.hooks // {}) as $before
        | ($before | with_entries(
            (.value | length) as $groups
            | .value |= map(
                (.hooks | length) as $count
                | .hooks |= map(select(mine | not))
                | select($count == 0 or (.hooks | length) > 0))
            | select($groups == 0 or (.value | length) > 0))) as $theirs
        | (reduce ($ours | to_entries[]) as $e ($theirs; .[$e.key] = (.[$e.key] // []) + $e.value)) as $after
        | if $after == {} and $before != {} then del(.hooks)
          elif $after == $before then . else .hooks = $after end
        """#

    private static func edit(_ file: URL, agent: CodingAgent, adding ours: String?) async throws {
        // Through a link (settings kept with other dotfiles), so the link stays one.
        let file = file.resolvingSymlinksInPath()
        let manager = FileManager.default
        // Still a link: what it's to isn't there (on a disk that's away, say). Writing would put a
        // file in its place, and the real settings would never be used again.
        guard (try? manager.destinationOfSymbolicLink(atPath: file.path)) == nil else { throw Problem.missingTarget }
        let original: Data?
        if manager.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file) else { throw Problem.unreadable }
            original = data
        } else {
            original = nil
        }
        switch hasExpectedLayout(original ?? Data()) {
        case nil: throw Problem.unreadable
        case false?: throw Problem.unexpectedLayout
        case true?: break
        }
        let mine = String(decoding: try JSONSerialization.data(withJSONObject: commands(agent)), as: UTF8.self)
        let blank = original.map { String(decoding: $0, as: UTF8.self) }?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        guard let edited = await Osascript.run(
            executable: URL(filePath: "/usr/bin/jq"),
            arguments: ["--indent", "2", "--argjson", "mine", mine, "--argjson", "ours", ours ?? "{}", program]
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
            // One is always there before the first change.
            let backup = backup(of: file)
            if let original, !isConnected(agent, settings: original) || !manager.fileExists(atPath: backup.path) {
                try original.write(to: backup, options: .atomic)
                try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: backup.path)
            }
            try Data((edited + "\n").utf8).write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        } catch {
            throw Problem.unwritable
        }
    }
}
