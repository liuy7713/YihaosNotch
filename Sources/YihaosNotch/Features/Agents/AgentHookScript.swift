import Foundation

/// The command Claude Code and Codex run at their hook events, installed in Application
/// Support by Connect. It never starts the app (a launch with arguments would pass
/// `SingleInstance` by) and never answers the agent: no output and exit 0, so the agent's
/// own prompt shows as usual.
///
/// The folder is the state: one small file for each agent that's waiting (the main one or
/// a subagent, in each session), written when it starts and deleted when that agent carries
/// on. The app watches the folder. A tool finishing while nothing waits, by far the most
/// common event, ends as soon as the event's name is known.
///
/// It also notes when the main agent finished something long, as a `.done` file. How long
/// is counted from the user's prompt, kept as `.began` (hidden, so it doesn't count as
/// something waiting).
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
    /// Codex can run other tools while an approval is up, and one from a turn that was
    /// stopped can end late, so only the tool that asked ends its own wait. Codex gives a
    /// tool's call an ID when it ends but not when it asks, so what asked is known by its
    /// turn and a checksum of the tool and its input: 32 bits, worked out inside jq, so the
    /// command itself is never written anywhere. A file lists what one agent has asked for;
    /// it goes with the last of them, or when their turn ends or another begins. Input that
    /// another hook changed doesn't match: that wait ends with the turn.
    ///
    /// For a command or a patch, Codex adds its reason and the like when it asks, so only
    /// the command counts. Any other tool's input is the same both times and counts whole:
    /// its "command" can be one argument of several.
    ///
    /// A finish is told once: `.told` says it was, so the notification that Claude Code has
    /// sat idle for a minute, which would come next, adds nothing. If the finish was too short
    /// to tell, that notification does. Claude Code can stop with work in the background,
    /// which wakes it with a prompt of its own: with subagents still at it, it isn't done; a
    /// command may be a server that never ends, so that's told, and told again if it's a
    /// while before Claude Code is next done. A stop another hook turned down is followed by
    /// one that says so, and the last one counts. Sessions run by a script aren't noted.
    ///
    /// Codex can report on a turn after the next has begun, so the main agent's turns are
    /// remembered in order. What an earlier one asks for, or that it began, is old news and
    /// ignored; its end and its tools still clear what it had asked for itself, and neither
    /// say nor unsay done. A turn that hasn't been heard of is taken for a new one once it asks
    /// for something: its start may have been missed, and then how long it took isn't known.
    ///
    /// Agents run hooks side by side, so each run holds a lock on its session (a folder,
    /// made atomically) while it looks and changes things. It waits for one about a second
    /// at most and then goes ahead regardless, so the agent is never held up, and clears one
    /// left behind by a run that was stopped.
    static let text = #"""
        #!/bin/sh
        # Installed by Yihao's Notch: notes which coding agent sessions are waiting for you,
        # and which finished something long.
        # Keeps only the session, its folder, the time and the app; nothing that was said.
        # Works inside its own folder, so every file it touches is named relative to it.
        agent=$1
        dir="${YIHAOS_NOTCH_WAITING:-$HOME/Library/Application Support/YihaosNotch/agents/waiting}"
        cd "$dir" 2>/dev/null || { cat >/dev/null; exit 0; }
        # Nothing to clear: only the start and end of a turn matter then.
        quiet=
        case $2 in
        clear)
          quiet=1
          for found in "./$agent"-* "./.$agent"-*.shown; do
            if [ -e "$found" ]; then quiet=; break; fi
          done
          ;;
        esac
        # Seconds of work that are worth saying it's done after.
        long=60
        {
          IFS= read -r event
          IFS= read -r session
          IFS= read -r sub
          IFS= read -r wait
          IFS= read -r kind
          IFS= read -r turn
          IFS= read -r ask
          IFS= read -r at
          IFS= read -r how
        } <<END
        $(/usr/bin/jq -r --arg agent "$agent" --arg quiet "$quiet" --arg app "${__CFBundleIdentifier:-}" '
          # Keys in one order at every depth; lists stay in theirs.
          def ordered:
            if type == "object" then to_entries | sort_by(.key) | map(.value |= ordered) | from_entries
            elif type == "array" then map(ordered) else . end;
          (.turn_id // "" | tostring | gsub("[^A-Za-z0-9_-]"; "")) as $turn
          | ($turn + "." + (if $agent == "codex" and $quiet == "" and .tool_name then
              [.tool_name, ((if .tool_name == "Bash" or .tool_name == "apply_patch"
                then .tool_input.command? else null end) // (.tool_input | ordered))]
              | tojson | reduce explode[] as $c (5381; (. * 33 + $c) % 4294967296) | tostring
            else "" end)) as $ask
          | (.hook_event_name // ""),
          (.session_id // "" | gsub("[^A-Za-z0-9_-]"; "")),
          (.agent_id // "" | gsub("[^A-Za-z0-9_-]"; "")),
          ({agent: $agent, cwd: (.cwd // ""), at: now, app: $app}
            + (if $agent == "codex" then {asks: [$ask]} else {} end) | tojson),
          (.notification_type // "" | gsub("[^A-Za-z0-9_]"; "")),
          $turn, $ask, (now | floor),
          (if .hook_event_name == "UserPromptSubmit" then
            if (.prompt | strings | startswith("<task-notification>")) // false then "woken" else "" end
          elif .hook_event_name == "Stop" then
            if any(.background_tasks[]?.type?; . == "subagent" or . == "workflow") then "unfinished"
            elif .stop_hook_active == true then "again" else "" end
          else "" end)
        ' 2>/dev/null)
        END
        [ -n "$session" ] || exit 0
        case $quiet$event in
        1UserPromptSubmit | 1Stop | 1SessionEnd) ;;
        1*) exit 0 ;;
        esac
        lock="./.$agent-$session.lock"
        held=
        tries=0
        gone=0
        while [ $tries -lt 20 ]; do
          if mkdir "$lock" 2>/dev/null; then held=1; break; fi
          tries=$((tries + 1))
          # Nobody has it, time after time: it can't be made here (a full disk, say).
          if [ -e "$lock" ]; then gone=0; else gone=$((gone + 1)); fi
          [ $gone -lt 4 ] || break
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
        began="./.$agent-$session.began"
        told="./.$agent-$session.told"
        session="./$agent-$session"
        file="$session-${sub:-main}"
        finished="$session-main.done"
        put() { printf '%s\n' "$wait" >"./.$$" && mv -f "./.$$" "$1"; }
        # When the turn it's on began, its name, and those before it, latest first ("-" for
        # one that isn't known).
        from= of= past=
        [ -e "$began" ] && read -r from of past <"$began"
        [ "$from" = - ] && from=
        [ "$of" = - ] && of=
        remember() { printf '%s %s %s\n' "${from:--}" "${of:--}" "$past" >"$began"; }
        # The next finish is counted from here.
        count() { from=$at; remember; }
        # (printf, not ":": when that can't write, as on a full disk, it ends the script as failed.)
        tell() { put "$finished"; printf "" >"$told"; count; }
        # On to another turn. Far more are kept than any report is late by.
        turned() {
          rm -f "$told"
          past=$(printf '%s ' $of $past | cut -d ' ' -f 1-200)
          of=$turn
        }
        # Late, from a turn before this one: no news about what the agent is doing now.
        late=
        if [ -n "$turn" ] && [ -z "$sub" ]; then
          case " $past " in *" $turn "*) late=1 ;; esac
          case $late$event in
          1PermissionRequest | 1UserPromptSubmit) exit 0 ;;
          PermissionRequest)
            # Its start wasn't seen. (A tool or an end that's news may be from long before.)
            if [ "$turn" != "$of" ]; then turned; from=; remember; fi
            ;;
          esac 2>/dev/null
        fi
        [ -n "$sub$late" ] || case $event in
        UserPromptSubmit)
          rm -f "$finished"
          if [ "$how" = woken ]; then
            rm -f "$told"
          # Added to the turn it's on: still the same work.
          elif [ -z "$turn" ] || [ "$turn" != "$of" ]; then
            turned
            case ${CLAUDE_CODE_ENTRYPOINT:-} in sdk*) ;; *) count ;; esac
          fi
          ;;
        Stop)
          # Only the turn that was timed can be said to have taken long.
          if [ -n "$from" ] && [ "$how" != unfinished ] && [ "${turn:-$of}" = "${of:-$turn}" ]; then
            if [ $((at - from)) -ge $long ] || { [ "$how" = again ] && [ -e "$told" ]; }; then tell; fi
          fi
          ;;
        SessionEnd) rm -f "$began" "$told" ;;
        Notification) ;;
        *) [ -e "$finished" ] && rm -f "$finished" ;;
        esac 2>/dev/null
        case $agent-$event in
        claude-PermissionRequest)
          put "$file.asked"
          ;;
        *-PermissionRequest)
          # With what this agent asked for earlier in the turn and still waits for.
          all=$(printf '%s\n' "$wait" | cat - "$file.json" "$file.seen" 2>/dev/null |
            /usr/bin/jq -cs --arg turn "$turn." '
              .[0] + {asks: ([.[1:][].asks // [] | .[] | select(startswith($turn))] + .[0].asks)}' 2>/dev/null)
          [ -n "$all" ] && wait=$all
          put "$file.json" && rm -f "$file.seen"
          ;;
        *-Notification)
          if [ "$kind" = permission_prompt ]; then
            # Marked before anything moves, so a run alongside that finds nothing left to
            # move finds the mark instead.
            for asked in "$session"-*.asked; do
              [ -e "$asked" ] || continue
              printf "" >"$shown"
              mv -f "$asked" "${asked%.asked}.json"
            done
            # A prompt whose request wasn't seen (connected while it was up).
            [ -e "$shown" ] || put "$file.json"
          elif [ "$kind" = idle_prompt ]; then
            # Finished a minute ago, and nobody has been back since.
            [ -e "$told" ] || tell
          else
            put "$file.json"
          fi
          ;;
        *-SessionEnd)
          for waiting in "$session"-*.asked "$session"-*.json "$session"-*.seen "$shown"; do
            [ -e "$waiting" ] && rm -f "$waiting"
          done
          ;;
        codex-*)
          for waiting in "$file.json" "$file.seen"; do
            [ -e "$waiting" ] || continue
            left=$(/usr/bin/jq -r --arg event "$event" --arg turn "$turn." --arg ask "$ask" '
              .asks as $asks
              | (if $asks == null or $turn == "." then []
                 elif $event == "PostToolUse" then
                   ($asks | index($ask)) as $i
                   | if $i == null then $asks else $asks[:$i] + $asks[$i + 1:] end
                 # A turn that ends takes its own asks along; one that begins (or is added
                 # to by the user) leaves only its own.
                 elif $event == "Stop" then $asks | map(select(startswith($turn) | not))
                 else $asks | map(select(startswith($turn))) end) as $left
              | if $left == [] then "" elif $left == $asks then "same" else .asks = $left | tojson end
            ' "$waiting" 2>/dev/null)
            case $left in
            same) ;;
            "") rm -f "$waiting" ;;
            *) wait=$left; put "$waiting" ;;
            esac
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
    static func install(in folder: URL = folder) throws {
        let file = folder.appending(path: "hook.sh")
        try FileManager.default.createDirectory(at: folder.appending(path: "waiting"), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    /// Brings an installed script up to this version of the app. The hook entries, which
    /// Codex has the user review, stay as they are. With `isWanted` (an agent is connected) one
    /// that's missing is put back: without it, nothing would ever show.
    static func refresh(isWanted: Bool, in folder: URL = folder) {
        let installed = try? Data(contentsOf: folder.appending(path: "hook.sh"))
        guard installed.map({ $0 != Data(text.utf8) }) ?? isWanted else { return }
        try? install(in: folder)
    }

    static func remove() { try? FileManager.default.removeItem(at: folder) }
}
