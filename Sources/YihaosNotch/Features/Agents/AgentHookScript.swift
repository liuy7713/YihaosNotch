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
    /// ends it. It can come again for asks already shown, so it leaves a mark (before moving
    /// anything) and adds nothing more until the main agent next carries on. Other
    /// notifications (a question, idle, a background agent) are the main agent's own wait.
    ///
    /// The app renames a Codex wait the user has been to look at to `.seen`: nothing says
    /// whether it was answered, so it's kept, out of the alert, until its agent carries on.
    ///
    /// Agents run hooks side by side, so each run holds a lock on its session (a folder,
    /// made atomically) while it looks and changes things. It waits for one about a second
    /// at most and then goes ahead regardless, so the agent is never held up, and clears one
    /// left behind by a run that was stopped.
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
        lock="./.$agent-$session.lock"
        held=
        tries=0
        while [ $tries -lt 20 ]; do
          if mkdir "$lock" 2>/dev/null; then held=1; break; fi
          tries=$((tries + 1))
          # Left by a run that was stopped (no run takes this long): looked at once.
          if [ $tries -eq 1 ] && [ -n "$(find "$lock" -maxdepth 0 -mtime +5s 2>/dev/null)" ]; then
            rmdir "$lock" 2>/dev/null
            continue
          fi
          # Short at first, as a run alongside is usually done in a moment: about a second
          # in all.
          if [ $tries -le 5 ]; then sleep 0.01; else sleep 0.06; fi
        done
        [ -n "$held" ] && trap 'rmdir "$lock" 2>/dev/null' EXIT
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
            # Marked before anything moves, so a run alongside that finds nothing left to
            # move finds the mark instead.
            for asked in "$session"-*.asked; do
              [ -e "$asked" ] || continue
              : >"$shown"
              mv -f "$asked" "${asked%.asked}.json"
            done
            # A prompt whose request wasn't seen (connected while it was up).
            [ -e "$shown" ] || put "$file.json"
          else
            put "$file.json"
          fi
          ;;
        SessionEnd)
          for waiting in "$session"-*.asked "$session"-*.json "$session"-*.seen "$shown"; do
            [ -e "$waiting" ] && rm -f "$waiting"
          done
          ;;
        *)
          for waiting in "$file.asked" "$file.json" "$file.seen"; do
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
