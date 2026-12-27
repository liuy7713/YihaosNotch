# Used by weigh.sh (sourced, not run): reading what macOS says, and setting a figure
# beside its budget.

# The script the coding agents run, taken out of the app's source (SOURCE is
# AgentHookScript.swift), so what's timed is what's shipped.
hook_script() {
  awk '/static let text = #"""/ { on = 1; next } on && /"""#/ { exit } on { sub(/^        /, ""); printf "%s%s", gap, $0; gap = "\n" }' "$1"
}

# MB (millions of bytes), as footprint's first lines give a process's memory in bytes.
footprint_mb() {
  awk '{ for (i = 1; i < NF; i++) if ($i == "Footprint:") { printf "%.1f\n", $(i + 1) / 1000000; exit } }'
}

# Seconds, from the processor time ps gives: 0:18.20, or 1:02:03.45 with hours.
cpu_seconds() {
  awk -F: 'NF { s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; printf "%.2f\n", s; exit }'
}

# The middle of the numbers on stdin, one a line.
median() {
  sort -n | awk '{ v[NR] = $1 } END { if (NR) print (NR % 2 ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2) }'
}

# What WINDOW_LOOK says: "yes" or "no" for each of the display being asleep, the screen being
# locked (or someone else's), and a window of the process NUMBER being on the screen. macOS
# answers these for any program: it needs no permission, and names and pictures aren't asked for.
WINDOW_LOOK='
ObjC.import("CoreGraphics"); ObjC.import("Foundation");
function run(argv) {
  const unwrap = (ref) => ObjC.deepUnwrap(ObjC.castRefToObject(ref));
  const session = unwrap($.CGSessionCopyCurrentDictionary()) || {};
  const shown = (unwrap($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, 0)) || [])
    .some((window) => window.kCGWindowOwnerPID == Number(argv[0]));
  const words = [$.CGDisplayIsAsleep($.CGMainDisplayID()),
    session.CGSSessionScreenIsLocked || !session.kCGSSessionOnConsoleKey, shown];
  return words.map((is) => is ? "yes" : "no").join(" ");
}'
window_look() { osascript -l JavaScript -e "$WINDOW_LOOK" "$1" 2>/dev/null; }

# Why a panel can't have been drawn, given looks at it (one a line on stdin); nothing when
# every one of them saw it. An app that isn't seen draws nothing, so its processor time
# would say nothing about the panel.
why_unseen() {
  awk 'NF != 3 { print "couldn'\''t tell whether it was on the screen"; said = 1; exit }
       $1 == "yes" { print "the display was asleep"; said = 1; exit }
       $2 == "yes" { print "the screen was locked"; said = 1; exit }
       $3 != "yes" { print "it wasn'\''t on the screen"; said = 1; exit }
       END { if (!NR && !said) print "couldn'\''t tell whether it was on the screen" }'
}

# One line for NAME: the share of one core that went between the processor times BEFORE and
# AFTER, SECONDS apart, beside BUDGET. ps counts in hundredths of a second, so none at all is
# only less than that. Where the app couldn't be seen, UNSEEN says why, and there's no figure.
cpu_line() {
  local name="$1" before="$2" after="$3" seconds="$4" budget="$5" unseen="${6:-}" least
  if [[ -n "$unseen" ]]; then
    printf '%-36s %10s   not measured: %s\n' "$name" "-" "$unseen"
  elif [[ "$before" != <->(|.<->) || "$after" != <->(|.<->) ]]; then
    weigh_line "$name" "" % "$budget"
  elif (( after - before < 0.005 )); then
    least="$(printf '%.2f' $(( 1.0 / seconds )))"
    printf '%-36s %10s   %s\n' "$name" "< $least %" "${budget:+under $budget %, }too little to read"
  else
    weigh_line "$name" "$(printf '%.2f' $(( (after - before) * 100.0 / seconds )))" % "$budget"
  fi
}

# One line for NAME: VALUE in UNIT beside BUDGET (empty for a figure without one). A figure
# over its budget, or one that couldn't be read, says so. Always succeeds: it only warns.
weigh_line() {
  local name="$1" value="$2" unit="$3" budget="$4" note=""
  if [[ "$value" != <->(|.<->) ]]; then
    printf '%-36s %10s   warning: couldn'\''t be read\n' "$name" "?"
    return 0
  fi
  if [[ -n "$budget" ]]; then
    note="under $budget $unit"
    (( value < budget )) || note+="   warning: over budget"
  fi
  printf '%-36s %10s   %s\n' "$name" "$value $unit" "$note"
}
