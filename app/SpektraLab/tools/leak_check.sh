#!/bin/bash
# leak_check.sh -- 漏光 on every surface that shows the frame (trap 33), in the running Debug app
# (Sources/Mac/FilmLab/FilmLabLeakCheck.swift): a RAW with a 6×9 film edge and a leak (光斑, 光带, 自动), read on 冲洗,
# 个性化, 导出's preview and in the exported file, each held against 个性化 inside the picture. The owner, 2026-12-20:
# "我前面加了漏光，但是到导出页就不同了" -- until 2.8.2 冲洗 laid a 6×9's leak on a 135 body.
#
#   tools/leak_check.sh [RAW] [--out DIR] [--app PATH] [--keep] [--capture] [--lang zh-Hans] [--remind-only]
#
# --remind-only: only 个性化's reminder that a new camera moved the leak (`FilmLabLeakCheck.reminder`), ~20 s.
#
# RAW defaults to the first Sony ARW found in RAW_decode_tests/A7m3 or FilmLab-samples/owner/sony-a7r5 beside the
# checkout. The app runs as a copy with a bundle identifier of its own (check_app.sh), under a scratch home
# (CFFIXED_USER_HOME) and a UserDefaults suite of its own (--defaults-suite, deleted at the end: trap 24), on a copy of
# the RAW (a develop writes a sidecar). --capture also draws the window at each surface (<out>/captures).
# Exit 0 when every surface agrees. A run under a minute developed nothing (trap 26): read <out>/run.log.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
# The product has been FilmLab.app since the rename; an older tree's SpektraLab.app still runs.
products="$here/build/DerivedData/Build/Products/Debug-maccatalyst"
out="$here/build/leak-check"; app="$products/FilmLab.app"; [[ -d "$app" ]] || app="$products/SpektraLab.app"
keep=0; raw=""; capture=(); lang=(); only=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out=$2; shift 2 ;;
    --app) app=$2; shift 2 ;;
    --keep) keep=1; shift ;;
    --capture) capture=(--capture-window CAPTURES); shift ;;
    --lang) lang=(--language "$2"); shift 2 ;;
    --remind-only) only=(--leak-check-remind-only); shift ;;
    -*) echo "unknown: $1"; exit 2 ;;
    *) raw=$1; shift ;;
  esac
done
if [[ -z "$raw" ]]; then
  common=$(git -C "$here" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
  main="${common%/.git}"
  for d in "$here/../../RAW_decode_tests/A7m3" "$main/RAW_decode_tests/A7m3" "$main/../FilmLab-samples/owner/sony-a7r5"; do
    if [[ -d "$d" ]]; then
      raw=$(find "$d" -maxdepth 1 -iname '*.ARW' | sort | head -1)
      [[ -n "$raw" ]] && break
    fi
  done
fi
[[ -f "$raw" ]] || { echo "leak-check: SKIPPED: no RAW (give one: tools/leak_check.sh RAW)"; exit 2; }
mkdir -p "$out"; out=$(CDPATH= cd -- "$out" && pwd)
[[ ${#capture[@]} -gt 0 ]] && capture=(--capture-window "$out/captures")
executable() { /usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist" 2> /dev/null; }
[[ -x "$app/Contents/MacOS/$(executable "$app")" ]] || { echo "no app at $app (build Debug first)"; exit 2; }
source "$here/tools/check_app.sh"; check_app_isolate "$app"
bin="$app/Contents/MacOS/$(executable "$app")"   # the copy's: FilmLab, whatever check_app.sh assumes
home=$(mktemp -d "${TMPDIR:-/tmp}/leak-check-home.XXXXXX")
suite="spk.leak-check.$(basename "$home")"
pid=""
cleanup() {
  [[ -n "$pid" ]] && kill "$pid" 2> /dev/null || true
  defaults delete "$suite" > /dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/$suite.plist"
  if [[ $keep -eq 1 ]]; then echo "home kept: $home"; else rm -rf "$home"; fi
  check_app_cleanup
}
trap cleanup EXIT INT TERM
log="$out/run.log"
start=$(date +%s)
echo "leak-check: $raw"
# `-filmlab.welcomed YES` (the argument domain: nothing persisted) and `--no-home`: a fresh suite would otherwise play
# FilmLab's greeting and welcome tour full screen over whatever the person is doing (`FilmLabHome.welcome`).
CFFIXED_USER_HOME="$home" "$bin" -filmlab.welcomed YES --no-home --library real --defaults-suite "$suite" --leak-check "$out" \
  --export-check-pictures "$raw" --export-check-exit ${capture[@]+"${capture[@]}"} ${lang[@]+"${lang[@]}"} ${only[@]+"${only[@]}"} > "$log" 2>&1 &
pid=$!
size=0; quiet=0
while kill -0 "$pid" 2> /dev/null; do
  sleep 1
  now=$(wc -c < "$log")
  if [[ $now -ne $size ]]; then size=$now; quiet=0; else quiet=$((quiet + 1)); fi
  if [[ $quiet -ge 300 ]]; then echo "leak-check: FAIL silent for 300 s: killed"; kill "$pid" 2> /dev/null || true; fi
done
code=0; wait "$pid" || code=$?
pid=""
grep "^leak-check:" "$log" || true
echo "leak-check: ran $(( $(date +%s) - start )) s, exit $code"
exit $code
