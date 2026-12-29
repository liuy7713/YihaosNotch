#!/bin/zsh
# Opens the published app on a Mac that's thrown away afterwards, and says whether it stays up:
# as on its first day, and with made-up content in the panel. Leaves pictures of the screen,
# and what macOS noted, in FOLDER. For GitHub's Macs (.github/workflows/check.yml): it would
# take over from the copy on your own.
#
#   ./scripts/try-launch.sh FOLDER
set -euo pipefail

[[ -n "${CI:-}" ]] || { echo "error: only for GitHub's Macs; it takes over from an installed copy." >&2; exit 1; }
OUT="${1:?a folder for the pictures}"
mkdir -p "$OUT"
WORK="$(mktemp -d)"
IMAGE="$WORK/YihaosNotch.dmg"
gh release download --pattern YihaosNotch.dmg --output "$IMAGE"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$WORK/image" "$IMAGE"
ditto "$WORK/image/Yihao's Notch.app" "$WORK/Yihao's Notch.app"
hdiutil detach -quiet "$WORK/image"
APP="$WORK/Yihao's Notch.app"
PROGRAM="$APP/Contents/MacOS/YihaosNotch"
sw_vers
echo "The app: $(defaults read "$APP/Contents/Info" CFBundleShortVersionString), for macOS $(defaults read "$APP/Contents/Info" LSMinimumSystemVersion) and later"
codesign --verify --deep --strict "$APP"

print "Total: 12.50\nVAT: 2.08" > "$WORK/Receipt.txt"
failed=0
# A name for the picture, then the arguments.
scene() {
  local name="$1" copy; shift
  "$PROGRAM" "$@" > "$OUT/$name.txt" 2>&1 &
  copy=$!
  sleep "${SETTLE:-12}"
  screencapture -x "$OUT/$name.png" || echo "error: no picture of $name"
  if kill -0 $copy 2>/dev/null; then
    echo "$name: up, $(footprint $copy 2>/dev/null | sed -nE 's/.*Footprint: ([0-9.]+ [KMG]B).*/\1/p' | head -1), $(ps -o %cpu= -p $copy)% of a processor"
    kill $copy; wait $copy 2>/dev/null || true
  else
    echo "error: $name: the app ended"; failed=1
  fi
}
scene first-day
for page in 0 1 2; do scene welcome-$page --demo --preview-welcome $page; done
used=(-welcomeCompleted 99 --demo)
scene closed $used
scene panel $used --preview-open
scene with-a-notch $used --preview-open --simulate-notch 185x32
scene settings $used --preview-settings
scene timer $used --preview-open --preview-timer
scene agents $used --preview-open --preview-sessions
scene file $used --preview-open --preview-convert "$WORK/Receipt.txt"
scene indicators $used --preview-hud

# Conversions, by what macOS has of its own for them, some of it another way on macOS 15.
converted() {
  local file="$1" format="$2" made=~/Downloads/"$3"
  SETTLE=25 scene "to-$format" $used --preview-open --preview-convert "$file" --preview-convert-to "$format"
  [[ -s "$made" ]] || { echo "error: $3 wasn't made"; failed=1; return; }
  cp "$made" "$OUT"
}
converted "$WORK/Receipt.txt" pdf Receipt.pdf
cp "$OUT/panel.png" "$WORK/Picture.png"
converted "$WORK/Picture.png" text Picture.txt
grep -q "Design review" "$OUT/Picture.txt" || { echo "error: the text in the picture was misread"; failed=1; }
converted "$WORK/Picture.png" heic Picture.heic
say -o "$WORK/Speech.aiff" "Hello" && converted "$WORK/Speech.aiff" m4a Speech.m4a
afinfo "$WORK/Speech.aiff" "$OUT/Speech.m4a" | grep "estimated duration"

sleep 5
cp ~/Library/Logs/DiagnosticReports/YihaosNotch*.ips "$OUT" 2>/dev/null && { echo "error: macOS noted a crash"; failed=1; }
log show --last 15m --predicate 'process == "YihaosNotch" AND messageType >= 16' --style compact > "$OUT/log.txt" 2>/dev/null || true
[[ $failed == 0 ]] && echo "The app stayed up."
exit $failed
