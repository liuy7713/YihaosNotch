# Shared by release.sh and publish-release.sh (sourced, not run).
#
# release.sh writes a manifest next to each disk image, dist/YihaosNotch-<version>.manifest,
# recording what went into it: the commit, version, build, the image's SHA-256 and the
# app's signer. publish-release.sh checks the image, the app inside it, the manifest and
# the tag on GitHub all agree before publishing anything, so the release notes describe
# the image that's uploaded, never whatever was built since.

# Who signed APP: "adhoc", the certificate's leaf hash (certificate leaf = H"…", the
# local identity) or its first Authority (a Developer ID). Fails if it isn't signed.
app_signer() {
  local details leaf authority
  details="$(codesign -dvv "$1" 2>&1)" || return 1
  if [[ "$details" == *"Signature=adhoc"* ]]; then
    print adhoc
    return
  fi
  leaf="$(codesign -d -r- "$1" 2>&1 | grep -o 'certificate leaf = H"[0-9a-f]*"' | head -1 || true)"
  if [[ -n "$leaf" ]]; then
    print -r -- "$leaf"
    return
  fi
  authority="$(print -r -- "$details" | sed -n 's/^Authority=//p' | head -1)"
  [[ -n "$authority" ]] || return 1
  print -r -- "$authority"
}

# Fails, saying why, if the app at APP still carries the build Mac's paths: debug-map
# entries (SO/OSO) in its executable, or "/Users/" anywhere in the bundle.
app_is_clean() {
  local bin="$1/Contents/MacOS/YihaosNotch" table entries
  table="$(nm -ap "$bin")" || { echo "error: couldn't read the symbols of ${1:t}." >&2; return 1; }
  entries="$(print -r -- "$table" | grep -cE ' (SO|OSO) ' || true)"
  if (( entries > 0 )); then
    echo "error: ${1:t} still has $entries debug-map entries (build.sh strips them)." >&2
    return 1
  fi
  if LC_ALL=C grep -rlaq '/Users/' "$1"; then
    echo "error: ${1:t} contains a path under /Users:" >&2
    LC_ALL=C grep -rla '/Users/' "$1" | sed 's/^/  /' >&2
    return 1
  fi
}

# What ties a program to its symbols: the UUID the linker gave it, which stripping and signing
# leave alone. Nothing if there's none.
build_id() {
  dwarfdump --uuid "$1" 2>/dev/null | awk '$1 == "UUID:" { print $2; exit }'
}

# Keeps SYMBOLS (a .dSYM) in FOLDER for as long as PROGRAM's crash reports may turn up, and
# prints where. Fails, saying why, unless they belong to PROGRAM. A second build of the same
# version gets a place of its own, as the first one may be out already.
keep_symbols() {
  local symbols="$1" program="$2" folder="$3" name="$4" id kept
  id="$(build_id "$program")"
  if [[ -z "$id" || "$(build_id "$symbols")" != "$id" ]]; then
    echo "error: ${symbols:t} isn't from the build of ${program:t} that's being released." >&2
    return 1
  fi
  kept="$folder/$name-${id[1,8]}.dSYM"
  if [[ "$(build_id "$kept")" != "$id" ]]; then
    if ! { mkdir -p "$folder" && rm -rf "$kept" && ditto "$symbols" "$kept"; }; then
      echo "error: couldn't keep the symbols in $folder." >&2
      return 1
    fi
  fi
  print -r -- "$kept"
}

# The value of KEY in MANIFEST (key=value lines).
manifest_value() {
  sed -n "s/^$2=//p" "$1" | head -1
}

# The commit the tag TAG names on origin (the peeled commit for an annotated tag),
# or nothing if it isn't there.
remote_tag_commit() {
  local lines
  lines="$(git ls-remote origin "refs/tags/$1" "refs/tags/$1^{}")" || return 1
  local peeled="$(print -r -- "$lines" | awk -v ref="refs/tags/$1^{}" '$2 == ref { print $1 }')"
  if [[ -n "$peeled" ]]; then
    print -r -- "$peeled"
  else
    print -r -- "$lines" | awk -v ref="refs/tags/$1" '$2 == ref { print $1 }'
  fi
}

# Whether GitHub's Check has passed for COMMIT, given its runs as JSON on stdin (what `gh run
# list` prints with the fields publish-release.sh asks for). Prints why not, unless the latest
# one did, and returns 0 passed, 1 did not pass, 2 has not finished, 3 has not run, or 4 when
# the answer couldn't be read. Only a push's run counts: a pull request's checks the branch
# merged into master, which is another commit. An earlier success doesn't make up for a later
# failure.
check_verdict() {
  local verdict
  verdict="$(/usr/bin/jq -r --arg commit "$1" '
    if type != "array" then error("not a list of runs") else . end
    | map(select(.event == "push" and .headSha == $commit)) | sort_by(.createdAt, .databaseId) | last
    | if . == null then "3 has not run for this commit"
      elif .status != "completed" then "2 has not finished (\(.status))"
      elif .conclusion != "success" then "1 did not pass (\(.conclusion))"
      else "0" end' 2>/dev/null)" || verdict=""
  [[ "$verdict" == [0-3]* ]] || verdict="4 could not be read"
  [[ "$verdict" == 0 ]] || print -r -- "${verdict#? }"
  return "${verdict[1]}"
}

# What GitHub says of its Actions, given its status page's list of services as JSON on stdin:
# "operational", or what's wrong ("major_outage"). Nothing if that can't be read.
actions_status() {
  /usr/bin/jq -r '[.components[] | select(.name == "Actions") | .status] | first // empty' 2>/dev/null || true
}

# Whether to publish, given what check_verdict returned, whether --without-check was asked for
# (true or false), and what actions_status printed. The option is for when there's no telling
# what the Check would say, so it never passes over a failure, nor a run that's still to
# finish. A commit without a run is mostly one that was pushed a moment ago, or whose branch
# wasn't: only while GitHub itself says that its Actions aren't working is that the reason.
may_publish() {
  local verdict="$1" without_check="$2" actions="$3"
  (( verdict == 0 )) && return 0
  [[ "$without_check" == true ]] || return 1
  case "$verdict" in
    3) [[ -n "$actions" && "$actions" != operational ]] ;;
    4) return 0 ;;
    *) return 1 ;;
  esac
}
