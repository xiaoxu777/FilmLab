#!/bin/bash
# double_check.sh -- a double exposure of two photographs walked through the Mac app's own path, on the engine
# (Sources/App/DoubleHarness.swift, RFC-048 §7). The Debug app is launched under a scratch home (CFFIXED_USER_HOME:
# its library, previews and the Mac library's records are the scratch's, never the person's), the two photographs
# are copied in, and the harness makes the double, develops it, measures film truth, swaps and balances it, drags
# Balance on the page's session (R2), tries the whole's white balance (R3) and an emptied layer's export (R10),
# edits its photographs by themselves and opens, develops and exports it again, and removes it.
# The app runs in the background, never activated, its window past the screen's corner (`--filmlab-window-park`,
# since 2026-12-27: launched by its executable it came to the front, with FilmLab's welcome over the screen).
#
#   tools/double_check.sh [BOTTOM_FILE TOP_FILE] [--edited] [--out DIR] [--app PATH]
#
# The photographs: by default the repository's own two. --edited: only the double made and its photographs edited
# after it (2026-12-27: a double whose photograph had been cropped, turned or given another film edge since it was
# made was refused every develop) -- the gate's row, about half a minute.
#
# While it runs, the app's footprint is sampled with `footprint -p` every 0.2 s (`footprint.tsv`): the number the
# cost model is fitted to (`phys_footprint`, not RSS, which cannot see the Metal pool; AGENTS.md). The harness's
# own `cost.txt` has each composed job's seed against the peak its job record measured.
#
# Exit 0 when every step did what it should, read from the harness's own last line (`open` hides the app's exit
# code). A full run with two RAWs takes about a minute; under ten seconds means the library never developed (look at
# the log before believing it).
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
source "$here/tools/check_app.sh"
pictures=(); out="$here/build/double-check"; app=""; more=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out=$2; shift 2 ;;
    --app) app=$2; shift 2 ;;
    --edited) more+=(--double-check-edited); shift ;;
    -*) echo "unknown: $1"; exit 2 ;;
    *) pictures+=("$1"); shift ;;
  esac
done
[[ ${#pictures[@]} -gt 0 ]] || pictures=("$here/SampleSources/overscan/plain_bund.jpg" "$here/SampleSources/overscan/plain_street.jpg")
[[ ${#pictures[@]} -eq 2 ]] || { echo "usage: tools/double_check.sh [BOTTOM TOP] [--edited] [--out DIR] [--app PATH]"; exit 2; }
for p in "${pictures[@]}"; do [[ -f "$p" ]] || { echo "double-check: NOT RUN: no photograph at $p"; exit 3; }; done
[[ -n "$app" ]] || app=$(check_app_built "$here")
[[ -d "$app" ]] || { echo "no app at $app (build Debug first)"; exit 2; }
# The app starts a check only for an absolute folder: a relative one is made absolute here (2026-11-14).
mkdir -p "$out"; out=$(CDPATH= cd -- "$out" && pwd)
# A copy with a bundle identifier of this run's own: the build's preferences are never reachable (tools/check_app.sh).
check_app_isolate "$app"
home=$(mktemp -d "${TMPDIR:-/tmp}/double-check-home.XXXXXX")
pid=""
cleanup() { [[ -n "$pid" ]] && kill "$pid" 2> /dev/null || true; rm -rf "$home"; check_app_cleanup; }
trap cleanup EXIT INT TERM
mkdir -p "$home/Desktop" "$home/in"
cp "${pictures[0]}" "$home/in/1-$(basename "${pictures[0]}")"
cp "${pictures[1]}" "$home/in/2-$(basename "${pictures[1]}")"
log="$out/run.log"
rm -f "$out/double-check.json"
start=$(date +%s)
check_app_open_background "$log" "CFFIXED_USER_HOME=$home" -- \
  "${check_app_args[@]}" --filmlab-window-park --library real --import "$home/in" --double-check --out "$out" ${more[@]+"${more[@]}"} \
  || { echo "double-check: FAIL the app did not start"; exit 1; }
: > "$out/footprint.tsv"
while kill -0 "$pid" 2>/dev/null; do
  f=$(footprint -p "$pid" 2>/dev/null | awk '/phys_footprint:/ {print $2, $3; exit}' || true)
  [[ -n "$f" ]] && printf "%s\t%s\n" "$(python3 -c 'import time; print(f"{time.time():.2f}")')" "$f" >> "$out/footprint.tsv"
  if [[ $(( $(date +%s) - start )) -ge 600 ]]; then echo "double-check: FAIL not done in 600 s: killed"; kill "$pid" 2> /dev/null || true; fi
  sleep 0.2
done
pid=""
echo "ran $(( $(date +%s) - start )) s"
grep "^double-check:" "$log" || true
awk -F'\t' '{split($2,a," "); v=a[1]; u=a[2]; if (u=="GB") v*=1024; if (u=="KB") v/=1024; if (v>m) m=v} END {printf "footprint -p peak: %.0f MB over %d samples\n", m, NR}' "$out/footprint.tsv"
grep -q "^double-check: done, \([0-9]*\) of \1 as they should be" "$log"
