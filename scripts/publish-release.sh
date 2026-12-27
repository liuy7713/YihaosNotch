#!/bin/zsh
# Publishes the current version as a GitHub Release, after release.sh has built it and
# the branch and tag are pushed:
#
#   ./scripts/publish-release.sh [--without-check] [NOTES.md]
#
# NOTES.md is what's new, in words for people using the app; without it the tagged
# commit's message is used.
#
# Uploads the disk image twice, as YihaosNotch-<version>.dmg and as YihaosNotch.dmg, so
# releases/latest/download/YihaosNotch.dmg (the README's download link) always gets the
# newest one, plus HOW-TO-OPEN.txt when the build isn't notarized. The notes give the
# image's SHA-256 and the signing certificate's hash, so people can check their copy.
# Both come from the image itself, after checking it against the manifest release.sh
# wrote and the tag on GitHub (see lib-release.sh). Needs the GitHub CLI (gh), signed in.
#
# GitHub's Check has to have passed for the tagged commit itself, which takes a few minutes
# after pushing it. --without-check publishes with a warning when GitHub can't say: its answer
# can't be had, or the Check hasn't run and GitHub's status page says its Actions aren't
# working. Never when the Check failed, or hasn't finished.
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

PLIST="$ROOT/Resources/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST")"
TAG="v$VERSION"
DMG="$ROOT/dist/YihaosNotch-$VERSION.dmg"
MANIFEST="$ROOT/dist/YihaosNotch-$VERSION.manifest"
HOW_TO="$ROOT/dist/HOW-TO-OPEN.txt"
source "$ROOT/scripts/lib-release.sh"

fail() { echo "error: $*" >&2; exit 1; }

WITHOUT_CHECK=false
[[ "${1:-}" == "--without-check" ]] && { WITHOUT_CHECK=true; shift; }
[[ "${1:-}" != -* ]] || fail "unknown option $1"

[[ -f "$DMG" ]] || fail "$DMG not found; run scripts/release.sh first"
[[ -f "$MANIFEST" ]] || fail "$MANIFEST not found; run scripts/release.sh (it writes one with each image)"
if gh release view "$TAG" >/dev/null 2>&1; then
  fail "a release for $TAG already exists"
fi

# The manifest describes this image, built from a committed tree.
SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
[[ "$(manifest_value "$MANIFEST" version)" == "$VERSION" ]] || fail "the manifest isn't for $VERSION"
[[ "$(manifest_value "$MANIFEST" sha256)" == "$SHA" ]] || fail "${DMG:t} has changed since release.sh built it"
[[ "$(manifest_value "$MANIFEST" dirty)" == false ]] || fail "${DMG:t} is a trial image from uncommitted changes"
COMMIT="$(manifest_value "$MANIFEST" commit)"
[[ -n "$COMMIT" ]] || fail "the manifest names no commit"

# The tag, here and on GitHub, is the commit the image was built from.
[[ "$(git rev-parse -q --verify "$TAG^{commit}" || true)" == "$COMMIT" ]] \
  || fail "$TAG here isn't the commit ${DMG:t} was built from ($COMMIT)"
REMOTE="$(remote_tag_commit "$TAG")" || fail "couldn't reach GitHub"
[[ -n "$REMOTE" ]] || fail "$TAG isn't on GitHub yet: git push origin HEAD $TAG"
[[ "$REMOTE" == "$COMMIT" ]] || fail "$TAG on GitHub is $REMOTE, but ${DMG:t} was built from $COMMIT"

# The Mac's own checks passed in release.sh; GitHub's use an older compiler and a clean copy.
RUNS="$(gh run list --workflow check.yml --commit "$COMMIT" \
  --json status,conclusion,event,headSha,createdAt,databaseId)" || RUNS=""
CHECKED=0 ACTIONS=""
VERDICT="$(print -r -- "$RUNS" | check_verdict "$COMMIT")" || CHECKED=$?
if (( CHECKED != 0 )); then
  if $WITHOUT_CHECK && (( CHECKED == 3 )); then
    ACTIONS="$(curl -fsS -m 20 https://www.githubstatus.com/api/v2/components.json 2>/dev/null | actions_status || true)"
  fi
  if ! may_publish "$CHECKED" "$WITHOUT_CHECK" "$ACTIONS"; then
    ! $WITHOUT_CHECK || echo "--without-check is only for when GitHub can't say (its Actions: ${ACTIONS:-not asked, or no answer})." >&2
    fail "GitHub's Check $VERDICT ($COMMIT). See: gh run list --workflow check.yml --commit $COMMIT"
  fi
  echo "warning: GitHub's Check $VERDICT ($COMMIT)${ACTIONS:+, and its Actions have a $ACTIONS}; publishing anyway, as --without-check asks." >&2
fi

WORK="$(mktemp -d)"
MOUNT=""
cleanup() {
  [[ -n "$MOUNT" ]] && hdiutil detach "$MOUNT" -quiet -force 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

# The app inside the image: its version, build and signer, never the build folder's.
mkdir "$WORK/mount"
MOUNT="$(hdiutil attach -nobrowse -readonly -noautoopen -mountrandom "$WORK/mount" "$DMG" 2>/dev/null \
  | awk -F'\t' '$NF ~ /^\// { print $NF }' | tail -1)"
[[ -n "$MOUNT" ]] || fail "couldn't open ${DMG:t}"
IMAGE_APP="$MOUNT/Yihao's Notch.app"
[[ -d "$IMAGE_APP" ]] || fail "${DMG:t} doesn't contain the app"
INFO="$IMAGE_APP/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$INFO")" == "$VERSION" ]] \
  || fail "the app in ${DMG:t} isn't version $VERSION"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$INFO")" == "$(manifest_value "$MANIFEST" build)" ]] \
  || fail "the app in ${DMG:t} isn't the build the manifest names"
SIGNER="$(app_signer "$IMAGE_APP")" || fail "the app in ${DMG:t} isn't signed"
[[ "$SIGNER" != adhoc ]] || fail "the app in ${DMG:t} is signed ad hoc"
[[ "$SIGNER" == "$(manifest_value "$MANIFEST" signer)" ]] || fail "the app in ${DMG:t} isn't signed as the manifest says"
hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -quiet -force
MOUNT=""
# The leaf hash names the certificate that signed this build; it's public, not a secret.
LEAF=""
[[ "$SIGNER" == certificate\ leaf* ]] && LEAF="$SIGNER"

if [[ -n "${1:-}" ]]; then
  CHANGES="$(<"$1")"
else
  CHANGES="$(git log -1 --format=%B "$TAG")"
fi

cp "$DMG" "$WORK/YihaosNotch.dmg"

{
  print -r -- "$CHANGES"
  print
  print -r -- "**Download:** YihaosNotch.dmg below. Needs a Mac with Apple silicon, with or without a notch, and macOS 15 or later."
  if [[ -f "$HOW_TO" ]]; then
    print
    # Step by step here too (a line each: GitHub keeps line breaks): people who meet the warning unprepared bin the app.
    print -r -- "**The first time you open it, macOS will warn you.** It says Apple could not verify the app, because it isn't registered with Apple's paid developer program. To open it:"
    print
    print -r -- "1. Click **Done**, not **Move to Bin** (or Move to Trash)."
    print -r -- "2. Open **System Settings › Privacy & Security**, scroll down to **Security** and click **Open Anyway** next to \"Yihao's Notch\" was blocked. This needs an administrator account."
    print -r -- "3. Click **Open Anyway** once more."
    print
    print -r -- "This allows only this app; the rest of your Mac's security stays as it is. Do it only for a copy downloaded from this page. More in HOW-TO-OPEN.txt below, or the README."
  fi
  print
  print -r -- "Only download it from this page. To check your copy:"
  print
  print -r -- '```'
  print -r -- "shasum -a 256 ~/Downloads/YihaosNotch.dmg"
  print -r -- "→ $SHA"
  if [[ -n "$LEAF" ]]; then
    print -r -- "codesign -d -r- \"/Applications/Yihao's Notch.app\""
    print -r -- "→ … $LEAF"
  fi
  print -r -- '```'
} > "$WORK/notes.md"

ASSETS=("$DMG" "$WORK/YihaosNotch.dmg")
[[ -f "$HOW_TO" ]] && ASSETS+=("$HOW_TO")

gh release create "$TAG" --verify-tag --title "Yihao's Notch $VERSION" \
  --notes-file "$WORK/notes.md" "${ASSETS[@]}"
echo "Published $TAG: https://github.com/liuy7713/YihaosNotch/releases/tag/$TAG"
