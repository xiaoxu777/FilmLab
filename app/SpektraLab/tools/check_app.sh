#!/bin/bash
# check_app.sh -- sourced (never run) by every script that launches the built app for a check: the app it launches
# is a COPY with a bundle identifier of the run's own, so the check can never read or write the preferences of
# the build it was copied from.
#
# Why (found 2026-11-13, twice): `CFFIXED_USER_HOME` moves the library, the caches and Application Support into a
# scratch home, and `--defaults-suite` gives the model's settings a suite of their own, but some two dozen
# singletons (`DevelopPanelPrefs.shared`, `AdjustLayout.shared`, every `@AppStorage`) read and write
# `UserDefaults.standard`, and that goes through cfprefsd to `~/Library/Preferences/<bundle id>.plist` -- for a
# Debug build `com.spektralab.mac.local`, the domain the owner's own Debug app reads. A copy named
# `com.spektralab.mac.check.<run>` has a domain nobody else reads, removed at the end.
#
#   source "$here/tools/check_app.sh"
#   app=$(check_app_built "$here")   # the Debug build: FilmLab.app, or an older tree's SpektraLab.app
#   check_app_isolate "$app"     # sets app, bin and check_bundle_id to the copy's; prints nothing
#   ...launch "$bin" "${check_app_args[@]}" ...
#   check_app_cleanup            # also run on EXIT: the copy, its domain's plist, its caches, its saved state
#
# What else keys off the bundle identifier, and why a check's own is harmless: Application Support's folder
# (`ImportService.root`: under the scratch home either way, so only its name changes -- `history_check.sh` reads
# it from the copy's Info.plist); the agents' socket (`AgentWire.socketPath`: a name of its own, which only keeps a
# check's agent from answering a Debug app's); the Storage page's cache folders (`LibraryPersistence.cacheFolders`:
# `~/Library/Caches/<id>` and `DARWIN_USER_CACHE_DIR/<id>`, the latter Metal's and Core Image's compiled shaders,
# so a check's first render compiles them afresh -- a one-off cost, not one the checks' bars measure; removed
# here). No keychain item is used by the app.

# The Debug build's product: FilmLab.app since the rename, SpektraLab.app in an older tree (2026-12-22: nine checks
# still looked for SpektraLab.app only, and said "no app" to a FilmLab build).
check_app_built() {
  local products="$1/build/DerivedData/Build/Products/Debug-maccatalyst"
  if [[ -d "$products/FilmLab.app" ]]; then echo "$products/FilmLab.app"; else echo "$products/SpektraLab.app"; fi
}

# An app's executable, as its Info.plist names it: FilmLab since the rename, SpektraLab before. The copy keeps the
# executable's name (only its folder is SpektraLab.app), so the path is never assumed.
check_app_bin() {
  local name; name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist" 2> /dev/null || true)
  echo "$1/Contents/MacOS/${name:-SpektraLab}"
}

# What every check written before FilmLab's home page and simple window (2026-11-22) launches with, right after the
# executable (the argument domain: nothing is persisted, the copy's own domain is removed at the end anyway):
# - `-filmlab.welcomed YES` and `--no-home`: a fresh suite otherwise plays FilmLab's greeting and welcome tour full
#   screen over whatever the owner is doing, and the home page covers the window the check drives
#   (`FilmLabHome.welcome`, `FilmLabHome.shown`; the owner's rule: no check copy ever shows them);
# - `-filmlab.showAdvanced YES`: 专业版, the window those checks were written against. 普通版 (the default) holds
#   back 编辑, the mask layers and 合成 whole (`FeatureFlags.simpleWindow`, `maskLayers`), so every case that makes a
#   layer failed, and a single photograph's 图层 panel is one line (32) instead of 140.
# The FilmLab-era checks (leak_check.sh, credit_mark_check.sh) pass the first two themselves and run in 普通版.
check_app_args=(-filmlab.welcomed YES --no-home -filmlab.showAdvanced YES)

check_app_isolate() {
  local source_app=$1
  [[ -d "$source_app" ]] || { echo "check_app: no app at $source_app"; return 2; }
  check_app_dir=$(mktemp -d "${TMPDIR:-/tmp}/spk-check-app.XXXXXX")
  local tag; tag=$(basename "$check_app_dir" | tr -cd 'A-Za-z0-9' | tr 'A-Z' 'a-z')
  check_bundle_id="com.spektralab.mac.check.$tag"
  ditto "$source_app" "$check_app_dir/SpektraLab.app"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $check_bundle_id" "$check_app_dir/SpektraLab.app/Contents/Info.plist"
  # The Info.plist is sealed by the outer signature only; the dylibs inside keep their own.
  codesign --force --sign - --preserve-metadata=entitlements,flags "$check_app_dir/SpektraLab.app" > /dev/null 2>&1 \
    || { echo "check_app: could not re-sign the copy"; return 2; }
  app="$check_app_dir/SpektraLab.app"
  bin=$(check_app_bin "$app")
  # Refuse rather than run in a shared domain.
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == "$check_bundle_id" ]] \
    || { echo "check_app: the copy kept its identifier"; return 2; }
  trap check_app_cleanup EXIT
}

check_app_cleanup() {
  [[ -n "${check_bundle_id:-}" ]] || return 0
  local id=$check_bundle_id
  defaults delete "$id" > /dev/null 2>&1 || true
  rm -f "$HOME/Library/Preferences/$id.plist"
  rm -rf "$HOME/Library/Caches/$id" "$HOME/Library/Saved Application State/$id.savedState" "$HOME/Library/HTTPStorages/$id"
  local buffer; buffer=$(getconf DARWIN_USER_CACHE_DIR 2> /dev/null || true)
  [[ -n "$buffer" ]] && rm -rf "${buffer%/}/$id"
  buffer=$(getconf DARWIN_USER_TEMP_DIR 2> /dev/null || true)
  [[ -n "$buffer" ]] && rm -rf "${buffer%/}/$id"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$check_app_dir/SpektraLab.app" > /dev/null 2>&1 || true
  rm -rf "$check_app_dir"
  check_bundle_id=""
}

# check_app_open_background LOG ENV... -- ARGS...: the copy launched as LaunchServices launches an app that must not
# come to the front (`open -g -n`: never activated, the owner's focus and frontmost app untouched; the owner's rule of
# 2026-11-16 for every check that drives the app), its stdout and stderr to LOG, each ENV (`NAME=value`) in its
# environment. Sets `pid` to the app's process (by its executable's path: the copy is the run's own). Returns 1 when
# no process came up in 20 s.
check_app_open_background() {
  local log=$1; shift
  local envs=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do envs+=(--env "$1"); shift; done
  [[ "${1:-}" == "--" ]] && shift
  # Removed, never emptied: `open --stdout` onto a file that is already there fails with -10810 and starts nothing
  # (measured 2026-11-16, macOS 27: the same launch onto a new file starts).
  rm -f "$log"
  open -g -n "${envs[@]}" --stdout "$log" --stderr "$log" "$app" --args "$@"
  pid=""
  local end=$(( $(date +%s) + 20 ))
  while [[ -z "$pid" && $(date +%s) -lt $end ]]; do
    pid=$(pgrep -f -n "$(basename "$check_app_dir")/SpektraLab.app/Contents/MacOS/$(basename "$bin")" || true)
    [[ -z "$pid" ]] && sleep 0.2
  done
  [[ -n "$pid" ]]
}
