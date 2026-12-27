#!/bin/zsh
# How heavy the app is, each figure beside its budget (docs/DEVELOPMENT.md, "Performance").
# Warns about a figure over its budget, and never stops anything because of one.
#
#   ./scripts/weigh.sh                    the app build.sh made
#   ./scripts/weigh.sh APP [IMAGE.dmg]    another copy, and its disk image's size
#   ./scripts/weigh.sh --jobs …           also what the big jobs cost (the MeasureTests), which
#                                         takes a release build of the tests
#
# It takes two and a half minutes. It starts the app twice, with made-up content: for 40
# seconds with the notch closed, then for 45 with the panel open, so that appears on the
# screen, and a minute more to see what's left of it once it has closed. The installed copy
# carries on beside it, and no permission is asked for. Leave the notch alone meanwhile, and
# the Mac otherwise idle, or the figures mean little.
#
# Both copies behave as on a MacBook with a notch, on any Mac: the panel is then in front of a
# full-screen app too, where a drawn notch would be out of sight. If it can't be seen all the
# same, as with the display asleep, its processor time isn't given.
#
# Environment: WEIGH_SECONDS is how long the processor is watched (default 30), WEIGH_SETTLE
# how long the app is left to settle first (default 10), WEIGH_CLOSED how long after the panel
# has closed its memory is read (default 60).
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
source "$ROOT/scripts/lib-weigh.sh"
zmodload zsh/datetime

# The budget. Keep in step with the table in docs/DEVELOPMENT.md.
PROGRAM_MB=10
DOWNLOAD_MB=4
IDLE_CPU=0.1
MEMORY_MB=60
HOOK_MS=30

JOBS=false
[[ "${1:-}" == "--jobs" ]] && { JOBS=true; shift; }
APP="${1:-$HOME/Library/Caches/YihaosNotch/Yihao's Notch.app}"
IMAGE="${2:-}"
PROGRAM="$APP/Contents/MacOS/YihaosNotch"
SECONDS_WATCHED="${WEIGH_SECONDS:-30}"
SETTLE="${WEIGH_SETTLE:-10}"
CLOSED="${WEIGH_CLOSED:-60}"
# Room for the last look at the panel before it closes.
PANEL_OPEN=$((SETTLE + SECONDS_WATCHED + 5))
[[ -x "$PROGRAM" ]] || { echo "error: no app at $APP; run scripts/build.sh first." >&2; exit 1; }
[[ -z "$IMAGE" || -f "$IMAGE" ]] || { echo "error: $IMAGE not found." >&2; exit 1; }

WORK="$(mktemp -d)"
COPY=""
# Only ever the copy started here, by its process number.
stop_copy() {
  [[ -n "$COPY" ]] || return 0
  kill "$COPY" 2>/dev/null || true
  wait "$COPY" 2>/dev/null || true
  COPY=""
}
finish() { stop_copy; rm -rf "$WORK"; }
trap finish EXIT
# zsh doesn't run the EXIT trap when a signal's own trap ends the script.
trap 'finish; exit 130' INT TERM HUP

megabytes() { printf '%.2f' $(( $(stat -f %z "$1") / 1000000.0 )); }
copy_seconds() { ps -o time= -p "$COPY" 2>/dev/null | cpu_seconds || true; }
copy_megabytes() { footprint -f bytes "$COPY" 2>/dev/null | footprint_mb || true; }

# Starts a copy with the flags given after NAME and CPU_BUDGET, leaves it alone, and
# prints what it used. It's left running, for `stop_copy`. Always with a development flag, so
# that it's a test copy (see SingleInstance) that keeps to made-up content and out of the
# folders the installed one works in, and with the settings that change what's drawn given,
# so that this Mac's own don't count.
weigh_copy() {
  local name="$1" cpu_budget="$2"; shift 2
  local before after looks unseen=""
  "$PROGRAM" --demo --simulate-notch 185x32 "$@" -welcomeCompleted "$WELCOME" -panelLook black \
    -showWithoutNotch 1 -calendarEnabled 1 -showLyrics 1 >/dev/null 2>&1 &
  COPY=$!
  sleep "$SETTLE"
  before="$(copy_seconds)"
  looks="$(window_look "$COPY")"
  sleep "$SECONDS_WATCHED"
  after="$(copy_seconds)"
  looks+=$'\n'"$(window_look "$COPY")"
  [[ -n "$before" && -n "$after" ]] || echo "warning: the app stopped by itself." >&2
  # With the notch closed, there's nothing to see that would cost anything.
  [[ "$*" != *--preview-open* ]] || unseen="$(print -r -- "$looks" | why_unseen)"
  weigh_line "Memory, $name" "$(copy_megabytes)" MB "$MEMORY_MB"
  cpu_line "Processor, $name" "$before" "$after" "$SECONDS_WATCHED" "$cpu_budget" "$unseen"
}

# The most common event by far, a tool finishing while nothing waits, sent to the script
# with a folder of its own: never the real one, and no agent's settings are looked at.
weigh_hook() {
  local payload='{"hook_event_name":"PostToolUse","session_id":"weigh","cwd":"/work","tool_name":"Bash","tool_input":{"command":"true"}}'
  local start
  mkdir "$WORK/waiting"
  hook_script "$ROOT/Sources/YihaosNotch/Features/Agents/AgentHookScript.swift" > "$WORK/hook.sh"
  if [[ ! -s "$WORK/hook.sh" ]]; then return 0; fi
  for _ in {1..20}; do
    start=$EPOCHREALTIME
    print -r -- "$payload" | YIHAOS_NOTCH_WAITING="$WORK/waiting" /bin/sh "$WORK/hook.sh" claude clear || return 0
    print $(( (EPOCHREALTIME - start) * 1000 ))
  done > "$WORK/times"
  printf '%.1f' "$(median < "$WORK/times")"
}

WELCOME="$(sed -n 's/.*static let welcomeVersion = \([0-9]*\).*/\1/p' Sources/YihaosNotch/Core/AppSettings.swift)"
[[ -n "$WELCOME" ]] || { echo "error: couldn't read the welcome's version from AppSettings.swift." >&2; exit 1; }

echo "Weighing $APP"
weigh_line "Program" "$(megabytes "$PROGRAM")" MB "$PROGRAM_MB"
[[ -z "$IMAGE" ]] || weigh_line "Download" "$(megabytes "$IMAGE")" MB "$DOWNLOAD_MB"
weigh_line "Agent hook, middle of 20" "$(weigh_hook)" ms "$HOOK_MS"
echo "Starting a test copy twice; the second opens the panel. Leave the notch alone for $((2 * (SETTLE + SECONDS_WATCHED) + CLOSED + 5)) seconds."
weigh_copy "notch closed" "$IDLE_CPU" --demo-meeting -showMusicActivity 0 -eventReminderMinutes 0
stop_copy
# Music playing, its bars and lyrics moving: as much as the panel does by itself. Then what's
# left of that once it has closed, in the same copy.
weigh_copy "panel open, music playing" "" --preview-open "$PANEL_OPEN"
sleep $((5 + CLOSED))
weigh_line "Memory, closed again for ${CLOSED} s" "$(copy_megabytes)" MB "$MEMORY_MB"
stop_copy
echo "(Processor: the app's own share of one core. What macOS does to draw it isn't in there.)"

if $JOBS; then
  echo "Jobs (a release build of the tests first)"
  if ! MEASURE=1 swift test -c release -Xswiftc -enable-testing --no-parallel --filter MeasureTests \
       --scratch-path "${YIHAOS_NOTCH_SCRATCH:-$HOME/Library/Caches/YihaosNotch/.build-check}" > "$WORK/jobs" 2>&1; then
    echo "warning: a job went over its limit, or didn't finish:"
    grep -E "error: |✘|↳" "$WORK/jobs" | head -40 || true
  fi
  # A test's own output can share its line with the test runner's.
  sed -n $'s/.*MEASURE\t//p' "$WORK/jobs" | awk -F'\t' '{ printf "%-50s %10s %s\n", $1, $2, $3 }'
fi
