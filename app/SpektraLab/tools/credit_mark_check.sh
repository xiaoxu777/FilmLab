#!/bin/bash
# credit_mark_check.sh -- 导出's FilmLab 水印 in the running Debug app (Sources/Mac/FilmLab/FilmLabCreditMarkCheck.swift): a RAW
# exported through the app's own batch in three cases (简约 at 1080 px; 纯图标 with a 6×9 film edge and a white border at full
# size; 简约 turned to portrait with a 135 film edge), each file's QR code read back by Vision and found inside the plate
# 导出's page draws. The owner, 2026-12-20: "导出照片的时候，可以添加…使用 filmlab 制作之类的水印，附上一个二维码".
#
#   tools/credit_mark_check.sh [RAW] [--out DIR] [--app PATH] [--keep] [--capture] [--lang zh-Hans]
#
# RAW defaults to the first Sony ARW found in RAW_decode_tests/A7m3 or FilmLab-samples/owner/sony-a7r5 beside the
# checkout. The app runs as a copy with a bundle identifier of its own (check_app.sh), under a scratch home
# (CFFIXED_USER_HOME) and a UserDefaults suite of its own (--defaults-suite, deleted at the end: trap 24), on a copy of
# the RAW. --capture also draws the window on 导出 for each case (<out>/captures). Exit 0 when every case passes.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
# The product has been FilmLab.app since the rename; an older tree's SpektraLab.app still runs.
products="$here/build/DerivedData/Build/Products/Debug-maccatalyst"
out="$here/build/credit-mark-check"; app="$products/FilmLab.app"; [[ -d "$app" ]] || app="$products/SpektraLab.app"
keep=0; raw=""; capture=(); lang=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out=$2; shift 2 ;;
    --app) app=$2; shift 2 ;;
    --keep) keep=1; shift ;;
    --capture) capture=(--capture-window CAPTURES); shift ;;
    --lang) lang=(--language "$2"); shift 2 ;;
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
[[ -f "$raw" ]] || { echo "credit-mark-check: SKIPPED: no RAW (give one: tools/credit_mark_check.sh RAW)"; exit 2; }
mkdir -p "$out"; out=$(CDPATH= cd -- "$out" && pwd)
[[ ${#capture[@]} -gt 0 ]] && capture=(--capture-window "$out/captures")
executable() { /usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist" 2> /dev/null; }
[[ -x "$app/Contents/MacOS/$(executable "$app")" ]] || { echo "no app at $app (build Debug first)"; exit 2; }
source "$here/tools/check_app.sh"; check_app_isolate "$app"
bin="$app/Contents/MacOS/$(executable "$app")"   # the copy's: FilmLab, whatever check_app.sh assumes
home=$(mktemp -d "${TMPDIR:-/tmp}/credit-mark-check-home.XXXXXX")
suite="spk.credit-mark-check.$(basename "$home")"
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
echo "credit-mark-check: $raw"
# `-filmlab.welcomed YES` (the argument domain: nothing persisted) and `--no-home`: a fresh suite would otherwise play
# FilmLab's greeting and welcome tour full screen over whatever the person is doing (`FilmLabHome.welcome`).
# Launched as `check_app_open_background` launches (`open -g -n`: never activated, the owner's focus untouched), with the
# process found by the copy's own executable (FilmLab since the rename, which that helper's pattern does not know).
rm -f "$log"
open -g -n --env "CFFIXED_USER_HOME=$home" --stdout "$log" --stderr "$log" "$app" --args \
  -filmlab.welcomed YES --no-home --library real --defaults-suite "$suite" --credit-mark-check "$out" \
  --export-check-pictures "$raw" --export-check-exit ${capture[@]+"${capture[@]}"} ${lang[@]+"${lang[@]}"}
end=$(( $(date +%s) + 20 ))
while [[ -z "$pid" && $(date +%s) -lt $end ]]; do
  # By the copy's folder and executable: LaunchServices runs it from /private/var, $TMPDIR says /var.
  pid=$(pgrep -f -n "$(basename "$check_app_dir")/SpektraLab.app/Contents/MacOS/$(basename "$bin")" || true)
  [[ -z "$pid" ]] && sleep 0.2
done
if [[ -z "$pid" ]]; then
  # Never leave a copy running from the folder the cleanup removes.
  pkill -f "$(basename "$check_app_dir")/SpektraLab.app/Contents/" 2> /dev/null || true
  echo "credit-mark-check: FAIL the app did not start"; exit 1
fi
size=0; quiet=0
while kill -0 "$pid" 2> /dev/null; do
  sleep 1
  now=$(wc -c < "$log" 2> /dev/null || echo 0)
  if [[ $now -ne $size ]]; then size=$now; quiet=0; else quiet=$((quiet + 1)); fi
  if [[ $quiet -ge 300 ]]; then echo "credit-mark-check: FAIL silent for 300 s: killed"; kill "$pid" 2> /dev/null || true; fi
done
pid=""
code=1
grep -q "^credit-mark-check: PASS" "$log" && code=0
grep "^credit-mark-check:" "$log" || true
echo "credit-mark-check: ran $(( $(date +%s) - start )) s, exit $code"
exit $code
