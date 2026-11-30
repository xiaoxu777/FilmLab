# filmlab_signing.zsh — shared by filmlab_sign.sh, filmlab_dmg.sh and filmlab_release.sh (source it, zsh only).
#
# Signing: the Developer ID identity below when the login keychain has it, otherwise ad-hoc ("-") as before.
# Nested code is signed inside-out (helpers and any other Mach-O first, nested bundles deepest first, the app
# last), never with --deep; hardened runtime and a secure timestamp for Developer ID. The app has no entitlements.
# Notarizing: `notarytool --keychain-profile FilmLab-notary`, a profile the owner stores themself. These functions
# never ask for, read or print a password.

FL_IDENTITY_NAME=${FL_IDENTITY_NAME:-"Developer ID Application: haoxuan xu (Z279W68W6M)"}
FL_TEAM=${FL_TEAM:-Z279W68W6M}
FL_NOTARY_PROFILE=${FL_NOTARY_PROFILE:-FilmLab-notary}

# The identity's SHA-1 when the keychain holds it (valid), else nothing. FL_ADHOC=1 forces ad-hoc.
fl_identity() {
  [[ ${FL_ADHOC:-0} == 1 ]] && return 0
  security find-identity -v -p codesigning 2>/dev/null \
    | awk -v n="\"$FL_IDENTITY_NAME\"" 'index($0, n) { print $2; exit }'
}

fl_is_macho() { [[ -f "$1" && ! -L "$1" ]] && file -b "$1" 2>/dev/null | grep -q 'Mach-O'; }

# fl_sign_app <app>: prints what it did; sets FL_SIGNED_WITH to "developer-id" or "ad-hoc".
fl_sign_app() {
  # The globs below need zsh's own rules, whatever the calling shell set.
  setopt local_options bare_glob_qual no_sh_glob no_ksh_glob extended_glob
  local app=${1:A} id ts kind f b main
  [[ -d "$app/Contents" ]] || { echo "No app at $app" >&2; return 1; }
  id=$(fl_identity)
  if [[ -n "$id" ]]; then
    ts=(--timestamp); kind=developer-id
  else
    id=-; ts=(--timestamp=none); kind=ad-hoc
  fi
  local -a sign=(codesign --force --options runtime "${ts[@]}" --sign "$id")
  main="$app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")"
  # 1. Every loose Mach-O (Contents/Helpers, Resources, Frameworks' dylibs…), deepest path first.
  local -a machos=()
  for f in "$app"/Contents/**/*(.N); do
    [[ "$f" == "$main" ]] && continue
    [[ "$f" == */_CodeSignature/* ]] && continue
    # The main executable of a nested bundle is signed with its bundle (step 2).
    [[ "$f" == *.(app|appex|framework|bundle|xpc)/Contents/MacOS/* || "$f" == *.framework/Versions/*/${f:t} ]] && continue
    fl_is_macho "$f" && machos+=("$f")
  done
  for f in ${(O)machos}; do "${sign[@]}" "$f" || return 1; done
  # 2. Nested bundles, deepest first.
  local -a bundles=("$app"/Contents/**/*.(app|appex|framework|bundle|xpc)(/N))
  for b in ${(O)bundles}; do "${sign[@]}" "$b" || return 1; done
  # 3. The app.
  "${sign[@]}" "$app" || return 1
  codesign --verify --strict --deep "$app" || { echo "codesign --verify failed for $app" >&2; return 1; }
  FL_SIGNED_WITH=$kind
  if [[ $kind == developer-id ]]; then
    echo "Signed with $FL_IDENTITY_NAME: $app (${#machos} nested executables, ${#bundles} nested bundles)"
  else
    if [[ ${FL_ADHOC:-0} == 1 ]]; then echo "Signed ad-hoc (FL_ADHOC=1): $app"
    else echo "Signed ad-hoc (no \"$FL_IDENTITY_NAME\" in the keychain): $app"; fi
  fi
}

# fl_team_of <path>: the Team ID the code is signed with, or nothing.
fl_team_of() { codesign -dv --verbose=2 "$1" 2>&1 | awk -F= '/^TeamIdentifier=/ { if ($2 != "not set") print $2 }'; }

# fl_notary_ready: 0 when the profile exists. Says how to make it otherwise (the owner types the password).
fl_notary_ready() {
  if xcrun notarytool history --keychain-profile "$FL_NOTARY_PROFILE" >/dev/null 2>&1; then return 0; fi
  cat >&2 <<EOF
Not notarized: the notary profile "$FL_NOTARY_PROFILE" is not in the keychain (or Apple could not be reached).
The owner creates it once, in Terminal, typing the app-specific password themself:
  xcrun notarytool store-credentials $FL_NOTARY_PROFILE --apple-id <Apple ID email> --team-id $FL_TEAM
(An app-specific password is made at https://account.apple.com › Sign-In and Security › App-Specific Passwords.)
EOF
  return 1
}

# fl_notarize <file.zip|file.dmg> <log-dir>: submit, wait, keep the log; 0 only when Accepted.
fl_notarize() {
  local file=$1 logs=$2 out id state
  mkdir -p "$logs"
  echo "Notarizing ${file:t} (this usually takes a few minutes)…"
  out=$(xcrun notarytool submit "$file" --keychain-profile "$FL_NOTARY_PROFILE" --wait --output-format json 2>"$logs/${file:t}.submit.err")
  print -r -- "$out" > "$logs/${file:t}.submit.json"
  id=$(print -r -- "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null)
  state=$(print -r -- "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' 2>/dev/null)
  [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$FL_NOTARY_PROFILE" "$logs/${file:t}.log.json" >/dev/null 2>&1
  if [[ "$state" != Accepted ]]; then
    echo "Notarization of ${file:t}: ${state:-failed} (see $logs)" >&2
    return 1
  fi
  echo "Notarized ${file:t} (id $id)"
}

# fl_staple <app|dmg>: staple and validate.
fl_staple() { xcrun stapler staple "$1" >/dev/null && xcrun stapler validate "$1"; }
