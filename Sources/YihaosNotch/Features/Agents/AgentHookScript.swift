import Foundation

/// The command Claude Code and Codex run at their hook events, installed in Application
/// Support by Connect. It never starts the app (a launch with arguments would pass
/// `SingleInstance` by) and never answers the agent: no output and exit 0, so the agent's
/// own prompt shows as usual.
///
/// The folder is the state: one small file per session that's waiting, written when it
/// starts and deleted when it carries on. The app watches the folder. A tool finishing
/// while nothing waits, by far the most common event, ends before any JSON is read.
enum AgentHookScript {
    /// jq comes with macOS 15. `$1` is the agent.
    ///
    /// Claude Code's notification that a prompt has gone unanswered doesn't say which
    /// subagent asked, but the permission request six seconds before it does. That's kept
    /// as `.asked` (not shown) and becomes the wait, so the main agent carrying on doesn't
    /// end a wait in one of its subagents.
    static let text = #"""
        #!/bin/sh
        # Installed by Yihao's Notch: notes which coding agent sessions are waiting for you.
        # Keeps only the session, its folder, the time and the app; nothing that was said.
        agent=$1
        dir="${YIHAOS_NOTCH_WAITING:-$HOME/Library/Application Support/YihaosNotch/agents/waiting}"
        [ -d "$dir" ] || { cat >/dev/null; exit 0; }
        case $2 in
        clear)
          set -- "$dir/$agent"-*
          [ -e "$1" ] || { cat >/dev/null; exit 0; }
          ;;
        esac
        {
          IFS= read -r event
          IFS= read -r session
          IFS= read -r sub
          IFS= read -r wait
        } <<END
        $(/usr/bin/jq -r --arg agent "$agent" --arg app "${__CFBundleIdentifier:-}" '
          (.hook_event_name // ""),
          (.session_id // "" | gsub("[^A-Za-z0-9_-]"; "")),
          (.agent_id // "" | gsub("[^A-Za-z0-9_-]"; "")),
          ({agent: $agent, cwd: (.cwd // ""), at: now, app: $app, sub: (.agent_id // "")} | tojson)
        ' 2>/dev/null)
        END
        [ -n "$session" ] || exit 0
        file="$dir/$agent-$session"
        put() { printf '%s\n' "$wait" >"$dir/.$$" && mv -f "$dir/.$$" "$1"; }
        case $event in
        PermissionRequest)
          if [ "$agent" = claude ]; then put "$file.asked"; else put "$file.json"; fi
          ;;
        Notification)
          if [ -e "$file.asked" ]; then mv -f "$file.asked" "$file.json"; else put "$file.json"; fi
          ;;
        SessionEnd)
          rm -f "$file.asked" "$file.json"
          ;;
        *)
          for waiting in "$file.asked" "$file.json"; do
            [ -e "$waiting" ] || continue
            asker=$(/usr/bin/jq -r '.sub // ""' "$waiting" 2>/dev/null)
            [ "$asker" = "$sub" ] && rm -f "$waiting"
          done
          ;;
        esac 2>/dev/null
        exit 0

        """#

    /// `~/Library/Application Support/YihaosNotch/agents`.
    static let folder = URL.applicationSupportDirectory.appending(path: "YihaosNotch/agents", directoryHint: .isDirectory)
    static let waitingFolder = folder.appending(path: "waiting", directoryHint: .isDirectory)
    static let file = folder.appending(path: "hook.sh")

    /// Writes the script and makes its folder.
    static func install() throws {
        try FileManager.default.createDirectory(at: waitingFolder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    /// Brings an installed script up to this version of the app. The hook entries, which
    /// Codex has the user review, stay as they are.
    static func refresh() {
        guard let installed = try? Data(contentsOf: file), installed != Data(text.utf8) else { return }
        try? install()
    }

    static func remove() { try? FileManager.default.removeItem(at: folder) }
}
