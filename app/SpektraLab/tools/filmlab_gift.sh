#!/bin/zsh
# Private gift builds share the ordinary builder's lock, never its product directory.
set -uo pipefail
unsetopt BG_NICE
export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 PYTHONUTF8=1
HERE=${0:A:h:h}
cd "$HERE" || exit 1
LOCK="$HERE/build/.filmlab-build.lock"
FONT="$HOME/Library/Fonts/ZhupipiHand-Regular.ttf"
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
TOKEN="pid $$ since $(date +%H:%M:%S) gift $RANDOM"
owned=0 heartbeat=0 child=0 acquiring=0 launching=0 interrupted=0 work='' final='' reason='打包没有完成，请查看日志。'
PYTHON=''

fail() { reason="$1"; exit 1; }
# The DMG step needs /Volumes/FilmLab free. An earlier FilmLab installer left open in Finder is ejected
# automatically when nothing is using it; anything else there stops the gift with a plain message.
free_volume() {
  [[ -e /Volumes/FilmLab ]] || return 0
  if hdiutil info | grep -B20 '/Volumes/FilmLab$' | grep -q 'image-path.*\.dmg$' \
     && [[ -z "$(lsof +D /Volumes/FilmLab 2>/dev/null | tail -n +2)" ]] \
     && hdiutil detach /Volumes/FilmLab -quiet; then
    echo '已自动推出之前打开的 FilmLab 安装盘。'
    return 0
  fi
  fail '桌面上有一个 FilmLab 安装盘正在使用，请先把它推出再试。'
}
owns_lock() { (( owned )) && [[ "$(cat "$LOCK/who" 2>/dev/null)" == "$TOKEN" ]]; }

# Snapshot before signalling: never discover and kill a newly started detach during cleanup.
collect_descendants() {
  local parent=$1 descendant
  for descendant in ${(f)$(pgrep -P "$parent" 2>/dev/null)}; do
    collect_descendants "$descendant"
    descendants+=("$descendant")
  done
}
terminate_tree() {
  local parent=$1 descendant
  local -a descendants=()
  collect_descendants "$parent"
  # Signal the DMG shell once, before waking its foreground command. A second signal
  # could interrupt its EXIT trap after it resets TERM to the default disposition.
  kill -TERM "$parent" 2>/dev/null || true
  for descendant in "${descendants[@]}"; do
    kill -TERM "$descendant" 2>/dev/null || true
  done
}
stop_child() {
  if (( child > 0 )); then
    terminate_tree "$child"
    wait "$child" 2>/dev/null || true
    child=0
  fi
}
on_signal() {
  if (( acquiring || launching )); then interrupted=1; return; fi
  trap '' INT TERM HUP
  reason='已停止打包。'
  stop_child
  exit 130
}
run() {
  # A terminal Ctrl-C must reach this supervisor, not race the DMG's own cleanup.
  # exec preserves the PID; descendants remain discoverable for targeted termination.
  launching=1
  "$PYTHON" -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "$@" &
  child=$!
  launching=0
  (( interrupted )) && on_signal
  wait "$child"
  local result=$?
  child=0
  return $result
}
cleanup() {
  local result=$?
  trap - EXIT
  trap '' INT TERM HUP
  stop_child
  if owns_lock; then
    echo '@@step restore'
    # Keep the heartbeat alive until all private products are removed and the wire is plain.
    if ! "$PYTHON" gen_project.py; then
      echo '严重错误：普通工程恢复失败，请先运行 python3 gen_project.py！' >&2
      reason='普通工程恢复失败，请查看日志并手动恢复。'
      result=1
    fi
    local app
    for app in "$HERE"/build/DerivedData-gift/Build/Products/**/FilmLab.app(N/); do
      "$LSREG" -u "$app" 2>/dev/null || true
      rm -rf "$app" || { result=1; reason='礼物应用清理失败，请查看日志。'; }
    done
    if [[ -n "$work" ]]; then
      [[ ! -d "$work/FilmLab.app" ]] || "$LSREG" -u "$work/FilmLab.app" 2>/dev/null || true
      rm -rf "$work" || { result=1; reason='临时文件清理失败，请查看日志。'; }
    fi
    # This font is private; the generator's staged copy has no use after restoration.
    rm -f "$HERE/build/greeting-font/${FONT:t}" || result=1
    if (( heartbeat > 0 )); then
      terminate_tree "$heartbeat"
      wait "$heartbeat" 2>/dev/null || true
    fi
    if owns_lock; then
      rm -rf "$LOCK" || { result=1; reason='打包锁清理失败，请查看日志。'; }
    fi
  fi
  if (( result == 0 )) && [[ -n "$final" ]]; then
    echo "@@done $final"
  else
    echo "@@fail $reason"
    (( result != 0 )) || result=1
  fi
  exit $result
}
trap cleanup EXIT
trap on_signal INT TERM HUP

mkdir -p build/gift build/dist || fail '无法创建打包目录。'
LOG="$HERE/build/gift/$(date +%Y%m%d-%H%M%S)-$$.log"
exec > >(tee -a "$LOG") 2>&1
echo "Log: $LOG"

for candidate in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
  if [[ -x "$candidate" ]] && "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
    PYTHON="$candidate"; break
  fi
done
[[ -n "$PYTHON" ]] || fail '需要 Python 3.10 或更新版本，请先安装 Homebrew Python。'
# Usage: filmlab_gift.sh NAME [--out-dir DIR]. No option keeps the original build/dist behaviour.
OUT_DIR=''
if [[ $# == 3 && "$2" == --out-dir ]]; then
  [[ -n "$3" ]] || fail '请选择保存安装盘的文件夹。'
  OUT_DIR=${3:a}
  set -- "$1"
fi
[[ $# == 1 ]] || fail '用法：filmlab_gift.sh 名字 [--out-dir 文件夹]'
if [[ -n "$OUT_DIR" ]]; then
  [[ -d "$OUT_DIR" && -w "$OUT_DIR" && -x "$OUT_DIR" ]] || fail '保存文件夹不存在或无法写入，请重新选择。'
  # Probe an actual write too: permissions/ACLs and a full disk can disagree with -w.
  probe=$(mktemp "$OUT_DIR/.filmlab-gift-check.XXXXXX") || fail '无法写入保存文件夹，请重新选择。'
  rm -f "$probe" || fail '无法清理保存文件夹中的临时文件，请重新选择。'
fi
NAME=$("$PYTHON" - "$1" <<'PY'
import sys, unicodedata
raw = sys.argv[1]
name = raw.strip()
bad = set("\"'<>&$\\/:")
if (not name or name.startswith('.') or len(name) > 60
        or len(name.encode('utf-8')) > 180
        or any(c in bad or unicodedata.category(c).startswith('C') for c in raw)):
    sys.exit(1)
print(name)
PY
) || fail '名字请用六十字以内的文字，避开路径和特殊符号。'
[[ -f "$FONT" ]] || fail '找不到猪屁屁手写体字体文件。'
free_volume
echo '@@step wait'
waited=0
# Same rule as filmlab_build.sh: a lock untouched for 25 minutes belongs to a build that died.
while true; do
  age=$(( $(date +%s) - $(stat -f %m "$LOCK" 2>/dev/null || date +%s) ))
  if (( age > 1500 )); then rm -rf "$LOCK"; fi
  # Defer a signal across mkdir + who so even this tiny acquisition window has an owner.
  acquiring=1
  if mkdir "$LOCK" 2>/dev/null; then
    owned=1
    echo "$TOKEN" > "$LOCK/who"
    acquiring=0
    (( interrupted )) && on_signal
    break
  fi
  acquiring=0
  (( interrupted )) && on_signal
  (( waited % 30 == 0 )) && echo "等别的打包完成… ($(cat "$LOCK/who" 2>/dev/null))"
  run sleep 2
  waited=$(( waited + 2 ))
done
(
  trap 'exit 0' INT TERM HUP
  while [[ "$(cat "$LOCK/who" 2>/dev/null)" == "$TOKEN" ]]; do
    touch "$LOCK"
    sleep 10 &
    wait $!
  done
) > /dev/null 2>&1 &
heartbeat=$!
echo '@@step prepare'
free_volume
work=$(mktemp -d "$HERE/build/gift/work.XXXXXX") || fail '无法创建临时目录。'
run "$PYTHON" gen_project.py --greeting-name "$NAME" --greeting-style A \
  --greeting-font "$FONT" --greeting-font-name ZhupipiHand-Regular || fail '礼物工程准备失败，请查看日志。'
echo '@@step build'
run xcodebuild -project SpektraLab.xcodeproj -scheme SpektraLab -configuration Release \
  -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath build/DerivedData-gift build \
  || fail '应用打包失败，请查看日志。'
BUILT="$HERE/build/DerivedData-gift/Build/Products/Release-maccatalyst/FilmLab.app"
VERSION=$("$PYTHON" - "$BUILT" "$NAME" "${FONT:t}" <<'PY'
import pathlib, plistlib, sys, unicodedata
app = pathlib.Path(sys.argv[1])
with (app / 'Contents/Info.plist').open('rb') as f:
    info = plistlib.load(f)
if info.get('FilmLabGreetingName') != sys.argv[2]:
    raise SystemExit('greeting mismatch')
if info.get('FilmLabGreetingFontFile') != sys.argv[3]:
    raise SystemExit('font metadata mismatch')
if not (app / 'Contents/Resources' / sys.argv[3]).is_file():
    raise SystemExit('font missing')
v = info['CFBundleShortVersionString']
if (not isinstance(v, str) or not v or len(v) >= 80 or v.startswith('.')
        or any(c in '/:' or unicodedata.category(c).startswith('C') for c in v)):
    raise SystemExit('invalid version')
print(v)
PY
) || fail '礼物名字或字体校验失败，请查看日志。'
run ditto "$BUILT" "$work/FilmLab.app" || fail '应用复制失败，请查看日志。'
echo '@@step dmg'
free_volume
run zsh tools/filmlab_dmg.sh "$work/FilmLab.app" "$work/installer.dmg" \
  || fail '安装盘制作失败，请查看日志。'
# Verify before publishing: even a failed verification never replaces a previous good gift.
run hdiutil verify "$work/installer.dmg" || fail '安装盘校验失败，请查看日志。'
if [[ -n "$OUT_DIR" ]]; then
  # Exclusive creation also protects a file arriving after the name check, across volumes.
  run "$PYTHON" - "$work/installer.dmg" "$OUT_DIR" "FilmLab-$VERSION-$NAME" > "$work/output-path" <<'PY'
import pathlib, shutil, signal, sys
def stop(signum, frame):
    raise SystemExit(128 + signum)
signal.signal(signal.SIGTERM, stop)
source, folder = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
stem = sys.argv[3]
number = 1
while True:
    target = folder / (stem + (f' {number}' if number > 1 else '') + '.dmg')
    try:
        output = target.open('xb')
    except FileExistsError:
        number += 1
        continue
    try:
        with output, source.open('rb') as data:
            shutil.copyfileobj(data, output)
    except BaseException:
        target.unlink(missing_ok=True)
        raise
    print(target)
    break
PY
  [[ $? == 0 ]] || fail '安装盘保存失败，请查看日志。'
  final=$(cat "$work/output-path")
else
  final="$HERE/build/dist/FilmLab-$VERSION-$NAME.dmg"
  mv -f "$work/installer.dmg" "$final" || fail '安装盘保存失败，请查看日志。'
fi
exit 0
