#!/bin/zsh
# Everything worth checking before a commit or a release, in under a minute and with no
# signing (so no Allow dialog): a debug build, the tests, the plists and the scripts'
# syntax.
#
#   ./scripts/check.sh
#
# YIHAOS_NOTCH_SCRATCH is another folder to build in, so that two of these at once (from
# two copies of the project, say) don't wait for or overwrite each other.
#
# Tests never touch Calendar, the camera, Apple events or event taps (those would ask
# for permissions on behalf of Terminal, or control the real Music app).
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
# Outside the project, which may sync to iCloud (see build.sh).
SCRATCH="${YIHAOS_NOTCH_SCRATCH:-$HOME/Library/Caches/YihaosNotch/.build-check}"
# On GitHub Actions (CI is set), a failure also prints the full output, folded.
full_output() {
  [[ -z "${CI:-}" ]] && return
  print "::group::Full output"; print -r -- "$1"; print "::endgroup::"
}

echo "› Plists"
plutil -lint -s Resources/*.plist Resources/*.entitlements
echo "› Script syntax"
for script in scripts/*.sh; do zsh -n "$script"; done
# Quiet unless something's wrong: warnings are shown, failures show the full output.
echo "› Build"
if ! out="$(swift build --scratch-path "$SCRATCH" 2>&1)"; then
  # The compiler's messages, without the build system's command lines.
  print -r -- "$out" | grep -E "(error|warning): " | grep -v "nonzero exit code" | head -40 || true
  full_output "$out"
  exit 1
fi
print -r -- "$out" | grep "warning:" || true
# On GitHub Actions, tests that never end are ended, and what they were at is shown: the job
# would be cut off without a word. They take three and a half minutes there, two at a time:
# with all of them at once, macOS's reader of web pages often ran out of its ten seconds.
run_tests() {
  if [[ -z "${CI:-}" ]]; then swift test --scratch-path "$SCRATCH" 2>&1; return; fi
  local log="$(mktemp)" tests watch result=0
  export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=2
  swift test --scratch-path "$SCRATCH" > "$log" 2>&1 &
  tests=$!
  (
    sleep 480
    stuck="$(pgrep -n swiftpm-testing)" || exit 0
    { echo "error: the tests were stuck; still running:"
      sed -nE 's/.*Test (.*) started\.$/\1/p' "$log" | grep -v '^case passing' | sort -u | while read -r name; do
        grep -qF -e "Test $name passed" -e "Test $name failed" -e "Test $name skipped" -e "Test $name with" "$log" || echo "error: $name"
      done
      sample "$stuck" 2 -mayDie 2>/dev/null | sed -n '/^Call graph/,/^Total number/p' | cut -c1-220 | head -1500
    } > "$log.stuck"
    kill -9 "$stuck"
  ) > /dev/null 2>&1 &  # or its sleep would keep the output open after the tests
  watch=$!
  wait $tests || result=$?
  kill $watch 2>/dev/null || true
  cat "$log"
  [[ ! -f "$log.stuck" ]] || cat "$log.stuck"
  return $result
}
echo "› Tests"
if ! out="$(run_tests)"; then
  # Compiler errors, or the failing tests and their issues.
  print -r -- "$out" | grep -E "(error|warning): |✘|↳" | grep -v "nonzero exit code" | head -60 || true
  full_output "$out"
  exit 1
fi
print -r -- "$out" | grep -E "^.*Test run with" || true
echo "All checks passed."
