# Used by build.sh --install (sourced, not run): replaces an installed app without ever
# leaving the folder without a working copy.

# Copies SRC to STAGED (beside the installed copy, so on the same volume) and checks the
# copy's signature. On failure removes what was copied and fails; the installed copy is
# untouched.
stage_app() {
  local src="$1" staged="$2"
  rm -rf "$staged"
  if ! ditto "$src" "$staged" 2>/dev/null || ! codesign --verify --strict "$staged" 2>/dev/null; then
    rm -rf "$staged"
    return 1
  fi
}

# Puts STAGED at TARGET: the old copy is moved aside, the new one moved in, and the old
# one put back if that fails. The old copy is deleted only once the new one is in place.
swap_in_app() {
  local staged="$1" target="$2"
  local previous="${target:h}/.${target:t}.previous"
  # An earlier install stopped after moving the old copy aside: that may be the only
  # working copy, so it goes back first.
  if [[ ! -e "$target" && -e "$previous" ]] && ! mv "$previous" "$target"; then
    rm -rf "$staged"
    return 1
  fi
  rm -rf "$previous"
  if [[ -e "$target" ]] && ! mv "$target" "$previous"; then
    rm -rf "$staged"
    return 1
  fi
  if ! mv "$staged" "$target"; then
    [[ -e "$previous" ]] && mv "$previous" "$target"
    rm -rf "$staged"
    return 1
  fi
  rm -rf "$previous"
}
