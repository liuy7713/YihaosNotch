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
