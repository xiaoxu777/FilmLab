#!/bin/bash
# drag_follow_check.sh -- a control's drag on the develop page, in the running app (the perf tour's `drag:` steps,
# Sources/Mac/FilmLab/FilmLabPerfTour.swift): the picture follows the hand and the page is not gone over at every step.
# The owner, 2026-12-22, on an M1 Max: "主要解决下现在渲染还有卡顿的问题". What made a drag stall was nothing of the
# engine's (18 ms a reprint): the settings were written to the defaults twice at every job, which re-ran the window's
# root (`@AppStorage` with a dotted key listens for any change of the store), and the edit was told to every view of
# the page at every step. A film-side drag showed no picture at all until the hand rested.
#
#   tools/drag_follow_check.sh [RAW] [--out DIR] [--app PATH] [--keep] [--self-test]
#
# What it holds, none of it a time (it passes on a loaded Mac; the times are `--timing`'s to print, never graded):
#   - a print-side drag (Print Brightness, 2 s) and a film-side one (Film Exposure) each end caught up, on the value
#     the hand left;
#   - under each, no more than 4 writes to any defaults store (1,216-1,329 before, in one 2 s print-side drag);
#   - under each, the page is told of the edit no more than 4 times while the hand moves (once a step before);
#   - the film-side drag lands at least 2 pictures while the hand moves (none before);
#   - under each and after it, the canvas draws the picture's twin for the screen (`DisplayPicture`: Core Graphics'
#     own conversion of the 16-bit Display P3 picture into the window's sRGB, which is what Core Animation makes of
#     it, made before the picture is handed over; drawn itself, each picture cost the main thread ~35 ms of waiting),
#     and the page's picture is the 16-bit one throughout;
#   - the twin is that picture on the window, to the bit (the tour's `twin` step: the twin and the picture itself each
#     on the page at rest, the window read back at 16 bits and as a shot takes it): no value differs. A twin from a
#     Metal kernel was 0.12 of 255 apart and 0.18 % of a shot's pixels a step off; one that kept the colours outside
#     sRGB 15-19 of 255; an 8-bit one 1.3.
#   - another photograph on the kept page keeps the film and paper panel (two switches between developed frames
#     mount no stock panel: made again for every frame, as 2.7.0-2.8.3 did, a switch lost 390-418 ms of frames in its
#     first 0.6 s against 283-329 kept). Held where the RAW's folder has a second RAW; said SKIPPED where it has not.
#   - zoomed to 100 %, the pass that draws the full-size picture's part on screen (`FullDetail`: two kernels compiled
#     from source) is not made on the main thread: made there, the page stood still for it the first time a picture
#     was zoomed in (one main-thread stall of 830-858 ms in three runs on an M1 Max, against 65-75 ms).
#   - what the jobs teach the cost model is kept in a file of the app's own, not the defaults, wherever the app runs on
#     its own defaults domain (a Release build; a Debug check's `--defaults-suite` keeps its own): any write to a
#     defaults store is a pass over the whole window (~70-80 ms), and the one left two seconds after the queue went
#     quiet showed as a lone long frame on 个性化 and at the end of an export. `tools/scheduler_selftest.swift` holds
#     the queue's side of it (no write to any defaults store, the old ones still read); this holds the app's wiring,
#     and is not one of --self-test's rules (a Debug copy cannot break it).
# --self-test runs it once per rule put back (`--filmlab-perf-off settingswrites|quietdrag|filmfollow|displaypicture|
# stockpanelkeep|fulldetail`) and passes when every one is red; the plain run must be green.
#
# The app runs as a copy with a bundle identifier of its own (check_app.sh), under a scratch home (CFFIXED_USER_HOME)
# and a defaults suite of its own, on a copy of the RAW, never activated (`open -g`), its window parked past the
# screen's corner (`--filmlab-window-park`), with `-filmlab.welcomed YES --no-home`.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
products="$here/build/DerivedData/Build/Products/Debug-maccatalyst"
out="$here/build/drag-follow-check"; app="$products/FilmLab.app"; [[ -d "$app" ]] || app="$products/SpektraLab.app"
keep=0; raw=""; selftest=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out=$2; shift 2 ;;
    --app) app=$2; shift 2 ;;
    --keep) keep=1; shift ;;
    --self-test) selftest=1; shift ;;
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
[[ -f "$raw" ]] || { echo "drag-follow-check: SKIPPED: no RAW (give one: tools/drag_follow_check.sh RAW)"; exit 2; }
# A second photograph for the switch: the next RAW of the same kind in the RAW's folder.
raw2=$(find "$(dirname "$raw")" -maxdepth 1 -iname "*.${raw##*.}" ! -name "$(basename "$raw")" | sort | head -1)
mkdir -p "$out"; out=$(CDPATH= cd -- "$out" && pwd)
executable() { /usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist" 2> /dev/null; }
[[ -x "$app/Contents/MacOS/$(executable "$app")" ]] || { echo "no app at $app (build Debug first)"; exit 2; }
source "$here/tools/check_app.sh"; check_app_isolate "$app"
bin="$app/Contents/MacOS/$(executable "$app")"
# The tour writes only under /private/tmp, the temporary folder or the check copy's own container.
scratch=$(mktemp -d "/private/tmp/drag-follow-check.XXXXXX")
home=""; suite=""; pid=""
cleanup_run() {
  [[ -n "$pid" ]] && kill "$pid" 2> /dev/null || true
  pid=""
  # The copy's own window state goes with each launch: restored, the app takes a parked frame for a broken one and puts
  # the window back on the screen ("launch heal") until it is parked again.
  if [[ -n "${check_bundle_id:-}" ]]; then
    defaults delete "$check_bundle_id" > /dev/null 2>&1 || true
    rm -rf "$HOME/Library/Saved Application State/$check_bundle_id.savedState"
  fi
  [[ -n "$suite" ]] && { defaults delete "$suite" > /dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/$suite.plist"; }
  [[ -n "$home" && $keep -eq 0 ]] && rm -rf "$home"
  home=""; suite=""
}
cleanup() { cleanup_run; [[ $keep -eq 1 ]] && echo "scratch kept: $scratch" || rm -rf "$scratch"; check_app_cleanup; }
trap cleanup EXIT INT TERM

# run NAME [app arguments...]: one launch; 0 when every rule holds, 1 when one does not, 3 when the app or its tour
# did not run at all (which is no rule's red). The rows are left in $out/NAME.jsonl.
run() {
  local name=$1; shift
  rm -f "$out/$name.jsonl"
  home=$(mktemp -d "$scratch/home.XXXXXX"); suite="spk.drag-follow-check.$(basename "$home")"
  local photos="$scratch/photos-$name"; mkdir -p "$photos"; cp "$raw" "$photos/"
  local rows="$scratch/$name.jsonl" log="$out/$name.log" file; file=$(basename "$raw")
  local steps="open:$file,drag:print,drag:exposure,twin"
  if [[ -n "$raw2" ]]; then
    cp "$raw2" "$photos/"
    local file2; file2=$(basename "$raw2")
    # The first goes to a frame not yet developed; the next two are between developed frames, and are the rule's.
    steps="$steps,goto:$file2,goto:$file,goto:$file2"
  fi
  steps="$steps,zoom:100,zoom:fit"
  rm -f "$rows" "$log"
  open -g -n --env "CFFIXED_USER_HOME=$home" --stdout "$log" --stderr "$log" "$app" --args \
    -filmlab.welcomed YES --no-home --library real --defaults-suite "$suite" --filmlab-window-park \
    --filmlab-perf-tour "$rows" --filmlab-perf-tour-source "$photos" \
    --filmlab-perf-tour-steps "$steps" "$@"
  local end=$(( $(date +%s) + 20 ))
  while [[ -z "$pid" && $(date +%s) -lt $end ]]; do
    pid=$(pgrep -f -n "$(basename "$check_app_dir")/SpektraLab.app/Contents/MacOS/$(basename "$bin")" || true)
    [[ -z "$pid" ]] && sleep 0.2
  done
  [[ -n "$pid" ]] || { echo "drag-follow-check: $name: the app did not start"; cleanup_run; return 3; }
  # The tour ends the app itself; a run of 240 s is not one.
  end=$(( $(date +%s) + 240 ))
  while kill -0 "$pid" 2> /dev/null; do
    [[ $(date +%s) -gt $end ]] && { echo "drag-follow-check: FAIL $name ran 240 s: killed"; kill "$pid" 2> /dev/null || true; }
    sleep 1
  done
  pid=""
  cp "$rows" "$out/$name.jsonl" 2> /dev/null || { echo "drag-follow-check: $name: the tour wrote nothing"; cleanup_run; return 3; }
  local code=0
  python3 - "$out/$name.jsonl" "$name" <<'PY' || code=1
import json, sys
path, name = sys.argv[1], sys.argv[2]
try: rows = [json.loads(l) for l in open(path)]
except OSError: print(f"drag-follow-check: {name}: the tour's rows could not be read"); sys.exit(1)
steps = {r["name"]: r for r in rows if r.get("ev") == "step"}
bad = []
for kind in ("drag:print", "drag:exposure"):
    s = steps.get(kind)
    if s is None or s.get("status") != "ok":
        bad.append(f"{kind}: {'missing' if s is None else s.get('status') + ' ' + str(s.get('reason', ''))}"); continue
    if not s.get("caught_up"): bad.append(f"{kind}: the picture is not of the value the hand left")
    if s.get("defaults_changes", 0) > 4: bad.append(f"{kind}: {s['defaults_changes']} writes to the defaults under the drag (at most 4)")
    if s.get("edit_told_during", 0) > 4: bad.append(f"{kind}: the page was told of the edit {s['edit_told_during']} times while the hand moved (at most 4)")
    if kind == "drag:exposure" and s.get("pictures_during", 0) < 2:
        bad.append(f"{kind}: {s.get('pictures_during', 0)} pictures landed while the hand moved (at least 2)")
    if not s.get("twin_during") or not s.get("twin_after"):
        bad.append(f"{kind}: the canvas drew the 16-bit Display P3 picture itself (its twin for the screen: under the drag {s.get('twin_during')}, after it {s.get('twin_after')})")
    if s.get("bits_after") != 16: bad.append(f"{kind}: the page is left a {s.get('bits_after')}-bit picture after the lift (16)")
    print(f"drag-follow-check: {name} {kind}: {s.get('pictures_during')} pictures in {s.get('drag_seconds', 0):.1f} s "
          f"({s.get('pictures_per_second', 0):.1f}/s), {s.get('drag_writes')} writes taken, told {s.get('edit_told_during')}, "
          f"defaults {s.get('defaults_changes')}, longest frame {s.get('max_gap_ms', 0):.0f} ms, {s.get('frames_over_50')} over 50 ms "
          f"(times printed, not graded)")
t = steps.get("twin")
if t is None or t.get("status") != "ok":
    bad.append(f"twin: {'missing' if t is None else t.get('status') + ' ' + str(t.get('reason', ''))}")
else:
    worst, mean, shot = t.get("twin_max_255", 99), t.get("twin_mean_255", 99), t.get("twin_shot_differing", -1)
    if worst > 0.01 or mean > 0.001 or shot != 0:
        bad.append(f"twin: the twin is not the picture on the window: {worst:.3f} of 255 at most at 16 bits, {mean:.4f} on average, {shot} pixels of a shot differ (none)")
    print(f"drag-follow-check: {name} twin: the twin and the 16-bit picture itself on the window, {t.get('twin_px')} px: "
          f"{worst:.3f} of 255 apart at most at 16 bits, {shot} pixels of a shot differ")
switches = [r for r in rows if r.get("ev") == "step" and str(r.get("name", "")).startswith("goto:")][1:]
if not switches:
    print(f"drag-follow-check: {name} SKIPPED switch: no second RAW beside the first")
for s in switches:
    if s.get("status") != "ok": bad.append(f"{s['name']}: {s.get('status')} {s.get('reason', '')}"); continue
    if s.get("stock_panel_mounts", 0) > 0:
        bad.append(f"{s['name']}: the film and paper panel was made again for the frame ({s['stock_panel_mounts']} mounted; none)")
    lost, t = 0.0, 0.0
    for gap in s.get("frame_gaps_ms", []):
        if t < 600 and gap > 20: lost += gap
        t += gap
    print(f"drag-follow-check: {name} {s['name']}: {s.get('stock_panel_mounts', 0)} stock panels mounted, "
          f"{lost:.0f} ms of frames lost in the first 0.6 s (times printed, not graded)")
z = next((r for r in rows if r.get("ev") == "step" and r.get("name") == "zoom:100"), None)
if z is None or z.get("status") != "ok" or "full_detail_on_main" not in z:
    bad.append(f"zoom:100: {'missing' if z is None else z.get('status') + ' ' + str(z.get('reason', 'the full-size pass was not made'))}")
else:
    if z["full_detail_on_main"]: bad.append("zoom:100: the full-size picture's pass was made on the main thread")
    print(f"drag-follow-check: {name} zoom:100: the full-size picture after {z.get('full_view_ms', 0) / 1000:.1f} s, its pass made "
          f"{'on' if z['full_detail_on_main'] else 'off'} the main thread, longest frame {z.get('max_gap_ms', 0):.0f} ms (times printed, not graded)")
started = next((r for r in rows if r.get("ev") == "start"), {})
if started.get("defaults_standard") and started.get("costs_kept") != "file" and "costsfile" not in name:
    bad.append(f"the cost model's corrections are kept in {started.get('costs_kept')} on the app's own defaults domain (a file)")
print(f"drag-follow-check: {name} the cost model's corrections are kept in: {started.get('costs_kept')} "
      f"({'the app' if started.get('defaults_standard') else 'a check'}'s defaults domain)")
for b in bad: print(f"drag-follow-check: {name} RED {b}")
sys.exit(1 if bad else 0)
PY
  cleanup_run
  return $code
}

start=$(date +%s)
echo "drag-follow-check: $raw (load $(sysctl -n vm.loadavg))"
code=0
if [[ $selftest -eq 1 ]]; then
  for rule in settingswrites quietdrag filmfollow displaypicture stockpanelkeep fulldetail; do
    rc=0; run "broken-$rule" --filmlab-perf-off "$rule" || rc=$?
    # A launch that did not run is tried once more: it is not the rule's red.
    if [[ $rc -eq 3 ]]; then rc=0; run "broken-$rule" --filmlab-perf-off "$rule" || rc=$?; fi
    case $rc in
      0) echo "drag-follow-check: FAIL the rule put back ($rule) was not caught"; code=1 ;;
      1) echo "drag-follow-check: caught $rule" ;;
      *) echo "drag-follow-check: FAIL $rule: the app did not run"; code=1 ;;
    esac
  done
  [[ $code -eq 0 ]] && echo "drag-follow-check: PASS self-test: every rule put back is red"
else
  rc=0; run plain || rc=$?
  if [[ $rc -eq 3 ]]; then rc=0; run plain || rc=$?; fi
  if [[ $rc -eq 0 ]]; then echo "drag-follow-check: PASS"; else echo "drag-follow-check: FAIL"; code=1; fi
fi
echo "drag-follow-check: ran $(( $(date +%s) - start )) s, exit $code"
exit $code
