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
