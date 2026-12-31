#!/bin/bash
# edge_crop_check.sh -- 片边 with a 成片 crop (2026-12-27; Sources/Mac/Layers/MacEdgeCropCheck.swift): what 冲洗, 二级调色
# and the crop page opened from them draw in the window, against the exported file, patch by patch; the crop page opened
# and closed; a box drawn there and exported; the original held up against it, the strip's picture and where the library's
# picture flies to. Several films, a straighten, turns and a flip, the photo's own cut, a crop
# with some of the film in it, a double.
# The app runs in the background, never activated, its window past the screen's corner (`--filmlab-window-park`).
#
#   tools/edge_crop_check.sh [A B] [--out DIR] [--app PATH] [--lang en|zh-Hans] [--only WORDS] [--long PX] [--pictures] [--switch | --record] [--keep]
#
# --only: the cases with these words in their names (several: 135|6x6). --long: the file's long edge. --pictures: what was compared, kept in DIR.
# --stale N: instead, whether the window's picture is the page's once it is back in sight (MacEdgeStaleCheck).
# Exit 3, NOT RUN: the system had the window out of sight while it was read; run it again, one copy at a time.
# --switch: instead of the pages, the edge switched on and off, other films taken and a film edge pasted after the crop was made:
# the file, the page and the tile keep the same part of the photograph (Sources/Mac/Layers/MacEdgeSwitchCheck.swift).
# --record: instead of the comparison, a hash of every picture that must not change (片边 off, no 成片 crop, 个性化, 导出, the
# files, a pair), to be held against another build's (--app) with diff.
# A and B: a photograph lying down and one standing; by default the repository's own two. The app is a copy with a bundle
# id of the run's own (tools/check_app.sh) under a scratch home: the owner's library and preferences are never read or
# written. About five minutes; --only for some of it.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
pictures=(); out="$here/build/edge-crop-check"; app=""; keep=0; more=(); lang=zh-Hans
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out=$2; shift 2 ;;
    --app) app=$2; shift 2 ;;
    --lang) lang=$2; shift 2 ;;
    --only) more+=(--edge-crop-only "$2"); shift 2 ;;
    --long) more+=(--edge-crop-long "$2"); shift 2 ;;
    --pictures) more+=(--edge-crop-pictures); shift ;;
    --stale) more+=(--edge-crop-stale "$2"); shift 2 ;;
    --switch) more+=(--edge-crop-switch); shift ;;
    --record) more+=(--edge-crop-record); shift ;;
    --keep) keep=1; shift ;;
    -*) echo "unknown: $1"; exit 2 ;;
    *) pictures+=("$1"); shift ;;
  esac
done
[[ ${#pictures[@]} -gt 0 ]] || pictures=("$here/SampleSources/overscan/plain_bund.jpg" "$here/SampleSources/overscan/plain_street.jpg")
[[ ${#pictures[@]} -eq 2 ]] || { echo "usage: tools/edge_crop_check.sh [A B] [--out DIR] [--app PATH] [--lang LANG] [--only WORDS] [--long PX] [--pictures] [--switch | --record] [--keep]"; exit 2; }
for p in "${pictures[@]}"; do [[ -f "$p" ]] || { echo "no picture at $p"; exit 2; }; done
mkdir -p "$out"; out=$(CDPATH= cd -- "$out" && pwd)
source "$here/tools/check_app.sh"
[[ -n "$app" ]] || app=$(check_app_built "$here")
[[ -d "$app" ]] || { echo "no app at $app (build Debug first)"; exit 2; }
check_app_isolate "$app"
home=$(mktemp -d "${TMPDIR:-/tmp}/edge-crop-home.XXXXXX")
suite="spk.edge-crop.$(basename "$home")"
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
rm -f "$out/report.json"
check_app_open_background "$log" "CFFIXED_USER_HOME=$home" -- \
  "${check_app_args[@]}" --filmlab-window-park --library real --defaults-suite "$suite" --language "$lang" \
  --import "$home/in" --window-size 1440x960 --notify-tag "edgecrop$$" \
  --edge-crop-check "$out" ${more[@]+"${more[@]}"} \
  || { echo "edge-crop-check: FAIL the app did not start"; exit 1; }
size=0; quiet=0
while kill -0 "$pid" 2> /dev/null; do
  sleep 1
  now=$(wc -c < "$log")
  if [[ $now -ne $size ]]; then size=$now; quiet=0; else quiet=$((quiet + 1)); fi
  if [[ $quiet -ge 120 ]]; then echo "edge-crop-check: FAIL silent for 120 s: killed"; kill "$pid" 2> /dev/null || true; fi
done
pid=""
grep "^edge-crop-check:" "$log" || true
grep -q "^edge-crop-check: NOT RUN" "$log" && exit 3
grep -q "^edge-crop-check: PASS" "$log"
