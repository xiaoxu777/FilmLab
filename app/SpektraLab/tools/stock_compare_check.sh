#!/bin/bash
# stock_compare_check.sh -- 胶片对比 in the running app (2026-12-26; Sources/Mac/MacStockCompareCheck.swift): the ＋ on a
# film card under a pointer, the comparison's own window (its way in and out, a change of photograph under it, 用这款,
# its saved sets), each pointer and key posted into the app's own queue (Sources/Mac/MacHIDPost.swift).
# The app runs in the background, never activated, and its windows are put past the screen's corner
# (`--filmlab-window-park`): nothing shows on the owner's screen.
#
#   tools/stock_compare_check.sh A B C [--out DIR] [--app PATH] [--parts plus,window,…] [--keep]
#
# The app is a copy with a bundle id of the run's own (tools/check_app.sh) under a scratch home: the owner's library,
# stars and preferences are never read or written. A run that prints nothing new for 240 s is killed and red.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
pictures=(); out="$here/build/stock-compare-check"; app=""; keep=0; parts=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out=$2; shift 2 ;;
    --app) app=$2; shift 2 ;;
    --parts) parts=$2; shift 2 ;;
    --keep) keep=1; shift ;;
    -*) echo "unknown: $1"; exit 2 ;;
    *) pictures+=("$1"); shift ;;
  esac
done
[[ ${#pictures[@]} -ge 3 ]] || { echo "usage: tools/stock_compare_check.sh A B C [--out DIR] [--app PATH] [--parts LIST] [--keep]"; exit 2; }
for p in "${pictures[@]}"; do [[ -f "$p" ]] || { echo "no picture at $p"; exit 2; }; done
mkdir -p "$out"; out=$(CDPATH= cd -- "$out" && pwd)
source "$here/tools/check_app.sh"
[[ -n "$app" ]] || app=$(check_app_built "$here")
[[ -d "$app" ]] || { echo "no app at $app (build Debug first)"; exit 2; }
check_app_isolate "$app"
home=$(mktemp -d "${TMPDIR:-/tmp}/stock-compare-home.XXXXXX")
suite="spk.stock-compare.$(basename "$home")"
pid=""
cleanup() {
  [[ -n "$pid" ]] && kill "$pid" 2> /dev/null || true
  defaults delete "$suite" > /dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/$suite.plist"
  if [[ $keep -eq 1 ]]; then echo "home kept: $home"; else rm -rf "$home"; fi
  check_app_cleanup
}
trap cleanup EXIT INT TERM
log="$out/run.log"
rm -rf "$out/captures"
start=$(date +%s)
more=(); [[ -n "$parts" ]] && more=(--stock-compare-parts "$parts")
[[ "$parts" == "leave-open" ]] && more+=(--stock-compare-quit -NSQuitAlwaysKeepsWindows YES)
check_app_open_background "$log" "CFFIXED_USER_HOME=$home" -- \
  -filmlab.welcomed YES --no-home --filmlab-window-park --library real --defaults-suite "$suite" \
  --stock-compare-check "$out" "${more[@]}" --capture-window "$out/captures" --export-check-exit ${SPK_CHECK_ARGS:-} \
  --export-check-pictures "${pictures[@]}" \
  || { echo "stock-compare-check: FAIL the app did not start"; exit 1; }
size=0; quiet=0
while kill -0 "$pid" 2> /dev/null; do
  sleep 1
  now=$(wc -c < "$log")
  if [[ $now -ne $size ]]; then size=$now; quiet=0; else quiet=$((quiet + 1)); fi
  if [[ $quiet -ge 240 ]]; then echo "stock-compare-check: FAIL silent for 240 s: killed"; kill "$pid" 2> /dev/null || true; fi
done
pid=""
code=1; grep -q "^stock-compare-check: PASS" "$log" && code=0
# --parts leave-open: the same copy and home launched again, to see what a relaunch brings back.
if [[ "$parts" == "leave-open" ]]; then
  log2="$out/run-relaunch.log"
  check_app_open_background "$log2" "CFFIXED_USER_HOME=$home" -- \
    -filmlab.welcomed YES --no-home --filmlab-window-park --library real --defaults-suite "$suite" -NSQuitAlwaysKeepsWindows YES \
    --stock-compare-check "$out" --stock-compare-parts relaunched --export-check-exit \
    --export-check-pictures "${pictures[@]}" \
    || { echo "stock-compare-check: FAIL the app did not start again"; exit 1; }
  quiet=0
  while kill -0 "$pid" 2> /dev/null; do sleep 1; quiet=$((quiet + 1)); [[ $quiet -ge 180 ]] && kill "$pid" 2> /dev/null; done
  pid=""
  grep -q "^stock-compare-check: PASS" "$log2" || code=1
  grep "^stock-compare-check:" "$log2" || true
fi
grep "^stock-compare-check:" "$log" || true
grep "^pointer:" "$log" | sort | uniq -c || true
echo "stock-compare-check: ran $(( $(date +%s) - start )) s, exit $code"
exit $code
