#!/bin/zsh
# Builds "Yihao's Notch.app" into ~/Library/Caches/YihaosNotch.
#   --install   also copy it to /Applications and (re)launch it
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

# Use full Xcode when present (SwiftUI's @State macro needs its plugins), without
# requiring `xcode-select` to be switched system-wide.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

APP_NAME="Yihao's Notch"
# Build outside the project folder, which may sync to iCloud: syncing a gigabyte of
# build products is pointless, and the metadata iCloud attaches to files breaks signing.
BUILD_DIR="$HOME/Library/Caches/YihaosNotch"
APP="$BUILD_DIR/$APP_NAME.app"
SYMBOLS="$BUILD_DIR/YihaosNotch.dSYM"
INSTALL_DIR=/Applications
# Where earlier versions installed it; removed on install so only one copy exists.
OLD_INSTALL_DIR="$HOME/Applications"

SWIFT_BUILD=(swift build -c release --arch arm64 --scratch-path "$BUILD_DIR/.build")
"${SWIFT_BUILD[@]}"
BIN_DIR="$("${SWIFT_BUILD[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/YihaosNotch" "$APP/Contents/MacOS/YihaosNotch"
# What turns the addresses in a crash report back into functions and lines, made while the
# program still has its debug map (docs/DEVELOPMENT.md, "Reading a crash report"). It names
# this Mac's folders, so it stays here; release.sh keeps one for each release.
rm -rf "$SYMBOLS"
dsymutil "$BIN_DIR/YihaosNotch" -o "$SYMBOLS"
# Without the debug map, which names every source file by its full path on this Mac, and
# without the names of the app's own functions, which it never uses: they're half of the
# program. Signed below, so the linker's signature this invalidates doesn't matter.
strip -x -no_code_signature_warning "$APP/Contents/MacOS/YihaosNotch"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# MIT asks for the notice in every copy, so it travels inside the app.
cp LICENSE "$APP/Contents/Resources/LICENSE"

# Sign with the local self-signed identity (see scripts/make-signing-identity.sh) so
# macOS keeps permissions across rebuilds. Falls back to ad-hoc signing.
# Hardened runtime: blocks DYLD_INSERT_LIBRARIES-style injection, which would otherwise
# let other software borrow the app's Camera, Calendar and Accessibility permissions.
ENTITLEMENTS="$ROOT/Resources/YihaosNotch.entitlements"
source "$ROOT/scripts/lib-signing.sh"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  # A release identity such as "Developer ID Application: …" from the login keychain
  # (release.sh sets this). Notarization needs the secure timestamp.
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" \
           --sign "$CODESIGN_IDENTITY" "$APP"
elif KEYCHAIN="$(signing_keychain)"; then
  echo "Signing: macOS will ask to let \"security\" use \"$SIGNING_SERVICE\". Click Allow."
  if ! PASSWORD="$(read_signing_password)"; then
    echo "error: couldn't read the signing password (denied, or run make-signing-identity.sh)." >&2
    exit 1
  fi
  # Re-lock however the script ends, including when signing fails under `set -e`.
  trap 'security lock-keychain "$KEYCHAIN" 2>/dev/null' EXIT
  if ! sec "unlock-keychain -p $PASSWORD $KEYCHAIN"; then
    unset PASSWORD
    echo "error: the signing keychain didn't unlock. Restore the identity with" >&2
    echo "       make-signing-identity.sh --restore <backup.p12> (see docs/DEVELOPMENT.md)." >&2
    exit 1
  fi
  unset PASSWORD
  IDENTITY=$(openssl x509 -in "$SIGNING_DIR/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" \
           --keychain "$KEYCHAIN" --sign "$IDENTITY" "$APP"
elif [[ -n "${REQUIRE_SIGNING_IDENTITY:-}" ]]; then
  # release.sh: a build for other people is never signed ad hoc.
  echo "error: no signing identity; a release can't be signed ad hoc. Restore it with" >&2
  echo "       make-signing-identity.sh --restore <backup.p12> (see docs/DEVELOPMENT.md)." >&2
  exit 1
else
  echo "warning: no local signing identity, signing ad-hoc (permissions reset on every build)."
  echo "         Run ./scripts/make-signing-identity.sh once to fix that."
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
fi

echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  source "$ROOT/scripts/lib-install.sh"
  TARGET="$INSTALL_DIR/$APP_NAME.app"
  # Copied and checked beside the installed app before anything is replaced, so a
  # failed copy leaves the old one working.
  STAGED="$INSTALL_DIR/.$APP_NAME.app.installing"
  if ! stage_app "$APP" "$STAGED"; then
    echo "error: couldn't copy the app into $INSTALL_DIR; the installed copy is unchanged." >&2
    exit 1
  fi
  # Only the installed copies: a test build running elsewhere (with development flags)
  # is left alone.
  for dir in "$INSTALL_DIR" "$OLD_INSTALL_DIR"; do
    pkill -fx "$dir/$APP_NAME.app/Contents/MacOS/YihaosNotch" 2>/dev/null || true
  done
  sleep 0.5
  if ! swap_in_app "$STAGED" "$TARGET"; then
    echo "error: couldn't replace $TARGET; the previous copy is still there." >&2
    open "$TARGET" 2>/dev/null || true
    exit 1
  fi
  rm -rf "$OLD_INSTALL_DIR/$APP_NAME.app"
  open "$TARGET"
  echo "Installed and launched $TARGET"
fi
