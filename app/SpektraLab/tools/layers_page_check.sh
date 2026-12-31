#!/bin/bash
# layers_page_check.sh -- the 蒙版 page's way in and back in the running app (2026-12-26;
# Sources/Mac/Layers/MacLayersPageCheck.swift): its row and 返回's bar pressed at their far end, Esc's order, B, ↑ ↓, the
# next photograph, 二级调色, a double and a pair. Each press and key is posted into the app's own queue.
# The app runs in the background, never activated, its window past the screen's corner (`--filmlab-window-park`).
#
#   tools/layers_page_check.sh [A B] [--out DIR] [--app PATH] [--lang en|zh-Hans] [--list] [--keep]
#
# --list: also ＋'s list. AppKit keeps a popover on the screen, so it shows for a second in the owner's corner: ask first.
# A and B: two photographs; by default the repository's own two. The app is a copy with a bundle id of the run's own
# (tools/check_app.sh) under a scratch home: the owner's library and preferences are never read or written. About a minute.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
pictures=(); out="$here/build/layers-page-check"; app=""; keep=0; more=(); lang=zh-Hans
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out=$2; shift 2 ;;
    --app) app=$2; shift 2 ;;
    --lang) lang=$2; shift 2 ;;
    --list) more=(--layers-page-check-list); shift ;;
    --keep) keep=1; shift ;;
    -*) echo "unknown: $1"; exit 2 ;;
    *) pictures+=("$1"); shift ;;
  esac
done
[[ ${#pictures[@]} -gt 0 ]] || pictures=("$here/SampleSources/overscan/plain_bund.jpg" "$here/SampleSources/overscan/plain_street.jpg")
[[ ${#pictures[@]} -eq 2 ]] || { echo "usage: tools/layers_page_check.sh [A B] [--out DIR] [--app PATH] [--lang LANG] [--list] [--keep]"; exit 2; }
for p in "${pictures[@]}"; do [[ -f "$p" ]] || { echo "no picture at $p"; exit 2; }; done
mkdir -p "$out"; out=$(CDPATH= cd -- "$out" && pwd)
source "$here/tools/check_app.sh"
[[ -n "$app" ]] || app=$(check_app_built "$here")
[[ -d "$app" ]] || { echo "no app at $app (build Debug first)"; exit 2; }
check_app_isolate "$app"
home=$(mktemp -d "${TMPDIR:-/tmp}/layers-page-home.XXXXXX")
suite="spk.layers-page.$(basename "$home")"
pid=""
cleanup() {
  [[ -n "$pid" ]] && kill "$pid" 2> /dev/null || true
  defaults delete "$suite" > /dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/$suite.plist"
  if [[ $keep -eq 1 ]]; then echo "home kept: $home"; else rm -rf "$home"; fi
  check_app_cleanup
}
trap cleanup EXIT INT TERM
mkdir -p "$home/in"; cp "${pictures[@]}" "$home/in/"
log="$out/run.log"
rm -rf "$out/captures" "$out/report.json"
check_app_open_background "$log" "CFFIXED_USER_HOME=$home" -- \
  "${check_app_args[@]}" --filmlab-window-park --library real --defaults-suite "$suite" --language "$lang" \
  --import "$home/in" --window-size 1440x960 --mac-drive --notify-tag "layerspage$$" \
  --layers-page-check "$out" ${more[@]+"${more[@]}"} --capture-window "$out/captures" \
  || { echo "layers-page-check: FAIL the app did not start"; exit 1; }
size=0; quiet=0
while kill -0 "$pid" 2> /dev/null; do
  sleep 1
  now=$(wc -c < "$log")
  if [[ $now -ne $size ]]; then size=$now; quiet=0; else quiet=$((quiet + 1)); fi
  if [[ $quiet -ge 120 ]]; then echo "layers-page-check: FAIL silent for 120 s: killed"; kill "$pid" 2> /dev/null || true; fi
done
pid=""
grep "^layers-page-check:" "$log" || true
grep -q "^layers-page-check: PASS" "$log"
