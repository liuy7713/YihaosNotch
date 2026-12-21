import Foundation

/// The command Claude Code and Codex run at their hook events, installed in Application
/// Support by Connect. It never starts the app (a launch with arguments would pass
/// `SingleInstance` by) and never answers the agent: no output and exit 0, so the agent's
/// own prompt shows as usual.
///
/// The folder is the state: one small file for each agent that's waiting (the main one or
/// a subagent, in each session), written when it starts and deleted when that agent carries
/// on. The app watches the folder. A tool finishing while nothing waits, by far the most
/// common event, ends before any JSON is read.
enum AgentHookScript {
    /// jq comes with macOS 15. `$1` is the agent.
    ///
    /// Claude Code's notification that a prompt has gone unanswered doesn't say which
    /// subagent asked, but the permission request six seconds before it does. That's kept
    /// as `.asked` (not shown), and a permission notification makes each of the session's
    /// asks a wait: showing one just answered beats missing one, and its agent carrying on
    /// ends it. It can come again for asks already shown, so it leaves a mark and adds
    /// nothing more until the main agent next carries on. Other notifications (a question,
    /// idle, a background agent) are the main agent's own wait.
    static let text = #"""
        #!/bin/sh
        # Installed by Yihao's Notch: notes which coding agent sessions are waiting for you.
        # Keeps only the session, its folder, the time and the app; nothing that was said.
        # Works inside its own folder, so every file it touches is named relative to it.
        agent=$1
        dir="${YIHAOS_NOTCH_WAITING:-$HOME/Library/Application Support/YihaosNotch/agents/waiting}"
        cd "$dir" 2>/dev/null || { cat >/dev/null; exit 0; }
        case $2 in
        clear)
          for found in "./$agent"-* "./.$agent"-*.shown; do [ -e "$found" ] && break; done
          [ -e "$found" ] || { cat >/dev/null; exit 0; }
          ;;
        esac
        {
          IFS= read -r event
          IFS= read -r session
          IFS= read -r sub
          IFS= read -r wait
          IFS= read -r kind
        } <<END
        $(/usr/bin/jq -r --arg agent "$agent" --arg app "${__CFBundleIdentifier:-}" '
          (.hook_event_name // ""),
          (.session_id // "" | gsub("[^A-Za-z0-9_-]"; "")),
          (.agent_id // "" | gsub("[^A-Za-z0-9_-]"; "")),
          ({agent: $agent, cwd: (.cwd // ""), at: now, app: $app} | tojson),
          (.notification_type // "" | gsub("[^A-Za-z0-9_]"; ""))
        ' 2>/dev/null)
        END
        [ -n "$session" ] || exit 0
        shown="./.$agent-$session.shown"
        session="./$agent-$session"
        file="$session-${sub:-main}"
        put() { printf '%s\n' "$wait" >"./.$$" && mv -f "./.$$" "$1"; }
        case $event in
        PermissionRequest)
          if [ "$agent" = claude ]; then put "$file.asked"; else put "$file.json"; fi
          ;;
        Notification)
          if [ "$kind" = permission_prompt ]; then
            moved=
            for asked in "$session"-*.asked; do
              [ -e "$asked" ] && mv -f "$asked" "${asked%.asked}.json" && moved=1
            done
            if [ -n "$moved" ]; then
              : >"$shown"
            elif [ ! -e "$shown" ]; then
              # A prompt whose request wasn't seen (connected while it was up).
              put "$file.json"
            fi
          else
            put "$file.json"
          fi
          ;;
        SessionEnd)
          for waiting in "$session"-*.asked "$session"-*.json "$shown"; do
            [ -e "$waiting" ] && rm -f "$waiting"
          done
          ;;
        *)
          for waiting in "$file.asked" "$file.json"; do
            [ -e "$waiting" ] && rm -f "$waiting"
          done
          # The main agent carried on: the next permission notification is news again.
          if [ -z "$sub" ] && [ -e "$shown" ]; then rm -f "$shown"; fi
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
