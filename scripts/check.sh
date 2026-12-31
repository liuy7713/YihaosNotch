#!/bin/zsh
# Everything worth checking before a commit or a release, in under a minute and with no
# signing (so no Allow dialog): a debug build, the tests, the plists and the scripts'
# syntax.
#
#   ./scripts/check.sh
#
# EVERY_CASE=1 runs the tests that normally take a sample (of the ways to write an amount, to
# hold a photo, to press Stop) with all of them, which takes about a minute more. release.sh does.
#
# ONLY=pattern runs only the tests whose name matches it, and TIMES=10 runs the tests ten times,
# as when one fails by chance. A pattern that no test matches fails. The tests picked run together,
# also on macOS 15, where a check of everything runs those of web pages apart and without the second
# try that some of them have.
#
# YIHAOS_NOTCH_SCRATCH is another folder to build in, so that two of these at once (from
# two copies of the project, say) don't wait for or overwrite each other.
#
# Tests never touch Calendar, the camera, Apple events or event taps (those would ask
# for permissions on behalf of Terminal, or control the real Music app).
set -euo pipefail
setopt extended_glob

TIMES="${TIMES:-1}"
[[ "$TIMES" == [1-9][0-9]# ]] || { echo "error: TIMES is how many times to run the tests, 1 or more, not \"$TIMES\"."; exit 1; }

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

# What macOS noted about a test process that crashed after `$1` (a file) was made: where it was, and
# what the other threads were at. Written a little after the crash.
crash_report() {
  local reports=() tries
  for tries in {1..30}; do
    reports=(~/Library/Logs/DiagnosticReports/swiftpm-testing-helper*.ips(Nom))
    [[ -n "$reports" && "$reports[1]" -nt "$1" ]] && break
    sleep 2
  done
  [[ -n "$reports" && "$reports[1]" -nt "$1" ]] || { echo "error: no crash report was found."; return; }
  python3 - "$reports[1]" <<'END'
import json, sys
report = json.loads(open(sys.argv[1]).read().split("\n", 1)[1])
images = [image.get("name", "?") for image in report.get("usedImages", [])]
crashed = report.get("faultingThread", 0)
print("error: crashed:", json.dumps(report.get("exception", {})), json.dumps(report.get("asi", {})))
threads = list(enumerate(report.get("threads", [])))
for index, thread in sorted(threads, key=lambda one: one[0] != crashed):
    print(f"Thread {index}{' (crashed)' if index == crashed else ''} {thread.get('queue') or thread.get('name') or ''}")
    for frame in thread.get("frames", [])[: 60 if index == crashed else 14]:
        lead = "error:   " if index == crashed else "    "
        place = f"{frame.get('sourceFile', '')}:{frame.get('sourceLine', '')}" if "sourceFile" in frame else ""
        print(lead + images[frame["imageIndex"]], frame.get("symbol", hex(frame.get("imageOffset", 0)))[:200], place)
END
}

echo "› Plists"
plutil -lint -s Resources/*.plist Resources/*.entitlements
echo "› Script syntax"
for script in scripts/*.sh; do zsh -n "$script"; done
# A checkout on GitHub Actions gives every file the time of the checkout, and the build system
# goes by times: with a build of nearly the same files at hand, it would still do all of it
# again. So each file gets a time made from what's in it.
if [[ -n "${CI:-}" ]]; then
  git ls-files -sz Package.swift Sources Tests |
    perl -0 -ne 'chomp; /^\d+ ([0-9a-f]{8})\S* \d\t(.*)/s and utime((1e9 + hex($1) % 5e8) x 2, $2)'
fi
# The app and its tests in one go. Quiet unless something's wrong: warnings are shown,
# failures show the full output.
echo "› Build"
if ! out="$(swift build --build-tests --scratch-path "$SCRATCH" 2>&1)"; then
  # The compiler's messages, without the build system's command lines.
  print -r -- "$out" | grep -E "(error|warning): " | grep -v "nonzero exit code" | head -40 || true
  full_output "$out"
  exit 1
fi
print -r -- "$out" | grep "warning:" || true
# For the workflow, which only keeps a build that was finished.
[[ -z "${GITHUB_OUTPUT:-}" ]] || echo "built=yes" >> "$GITHUB_OUTPUT"
# On GitHub Actions, tests that never end are ended, and what they were at is shown: the job
# would be cut off without a word. They take about three and a half minutes there, two at a time:
# with all of them at once, macOS's reader of web pages often ran out of its ten seconds. (Swift
# heeds that number from 6.3 on, so not with Xcode 26.3 on macOS 15: see all_tests.)
run_tests() {
  if [[ -z "${CI:-}" ]]; then swift test --skip-build --scratch-path "$SCRATCH" "$@" 2>&1; return; fi
  local log="$(mktemp)" began="$(mktemp)" tests watch result=0 before after limit=$(( ${+EVERY_CASE} ? 1200 : 480 ))
  # One after another they take 17 minutes.
  [[ -z "$apart" ]] || limit=1800
  before=("$(getconf DARWIN_USER_TEMP_DIR)"/*(N:t))
  export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=2
  swift test --skip-build --scratch-path "$SCRATCH" "$@" > "$log" 2>&1 &
  tests=$!
  (
    sleep $limit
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
  if grep -q "unexpected signal" "$log"; then crash_report "$began"; fi
  # Tests are to remove their files: on a Mac that's kept they'd add up, to 5 GB once. Theirs have
  # a UUID in their names, unlike those of macOS and Swift's own tools.
  after=("$(getconf DARWIN_USER_TEMP_DIR)"/*(N:t))
  after=(${(M)${after:|before}:#*[0-9A-F](#c8)-([0-9A-F](#c4)-)(#c3)[0-9A-F](#c12)*})
  (( ! $#after )) || echo "warning: the tests left behind $#after: ${after[1,20]}"
  return $result
}
# Runs these tests and says what they said. Swift calls it a pass when no test ran at all, as with a
# name that's misspelt: here that fails, and so does any of the tests named in $1 not having run.
run_group() {
  local needed=(${=1}) said name result=0
  shift
  said="$(run_tests "$@")" || result=1
  print -r -- "$said"
  (( result == 0 )) || return 1
  if ! grep -qE "Test [^ ]+\(.* passed after" <<< "$said"; then
    echo "error: no test ran${ONLY:+, as nothing but skipped ones matches $ONLY}."
    return 1
  fi
  for name in $needed; do
    grep -qE "Test $name\(.* passed after" <<< "$said" || { echo "error: no test called $name ran; see web_pages in check.sh."; result=1; }
  done
  return $result
}
# The tests that have macOS read a web page. On macOS 15 that has run out of its ten seconds while
# other tests ran, so there they come first and one after another, their cases too, and none of them
# gets a second try (WEB_PAGES_ALONE). The rest runs whatever they say, one after another as well:
# Swift can't be told a number there, and with all at once a test that takes a second waited five
# minutes for its turn. Not with ONLY.
web_pages=(aWebPageReadsTheSame goingThroughALongPageHoldsNothingUp messyPagesReadTheSame
  aPageNamedLikeADocumentAsksForNothing otherDocumentsLostPicturesAreMentioned readingThePagesAsksTheWebForNothing readsTheSameWordsHoweverTheyWereSaved)
[[ "$(sw_vers -productVersion)" == 15.* ]] && apart=yes || apart=
all_tests() {
  if [[ -n "${ONLY:-}" ]]; then run_group "" --filter "$ONLY"; return; fi
  if [[ -z "$apart" ]]; then run_group "$web_pages"; return; fi
  local result=0 pattern="/(${(j:|:)web_pages})\\("
  echo "Web pages, one after another:"
  # Verbose, to see each case end before the next one starts.
  WEB_PAGES_ALONE=1 run_group "$web_pages" --no-parallel --verbose --filter "$pattern" || result=1
  echo "All other tests:"
  run_group "" --no-parallel --skip "$pattern" || result=1
  return $result
}
echo "› Tests"
if [[ -n "${ONLY:-}" ]]; then
  echo "Only those that match $ONLY, in one go: web pages aren't read apart from the rest, and may get a second try."
fi
summary="Test run with|^Web pages, one|^All other tests:|^warning: the tests|^Dirty receipts|^A second try|^error: no test"
failed=0
for turn in {1..$TIMES}; do
  (( TIMES == 1 )) || echo "Turn $turn of $TIMES, $(date +%T), load $(sysctl -n vm.loadavg), $(df -h / | awk 'END { print $4 }') free"
  if ! out="$(all_tests)"; then
    # Compiler errors, or the failing tests and their issues.
    print -r -- "$out" | grep -E "(error|warning): |✘|↳" | grep -vE "nonzero exit code|swift-frontend" | head -60 || true
    print -r -- "$out" | grep -E "$summary" || true
    full_output "$out"
    failed=$((failed + 1))
    continue
  fi
  print -r -- "$out" | grep -E "$summary" || true
  [[ -z "${ONLY:-}$apart" ]] || full_output "$out"
done
(( TIMES == 1 )) || echo "Failed: $failed of $TIMES"
(( failed == 0 )) || exit 1
[[ -z "${ONLY:-}" ]] || { echo "Passed, with only the tests that match $ONLY."; exit 0; }
echo "All checks passed."
