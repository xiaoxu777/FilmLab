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
CACHE="$HERE/build/gift-base"
PLACEHOLDER='FilmLab 礼物'
restore_needed=0 private_products=0 probe='' stage=prepare started=$SECONDS total_start=$SECONDS
typeset -A times

fail() { reason="$1"; exit 1; }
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
finish_stage() {
  local seconds=${1:-$(( SECONDS - started ))} note=${2:-}
  times[$stage]=$seconds
  print -r -- "@@time $stage $seconds${note:+ ($note)}"
  stage=''
}
begin_stage() {
  stage=$1
  started=$SECONDS
  print -r -- "@@step $stage"
}

# Inspect only the Info plists selected by build configurations. A stale, unreferenced
# greeting plist from an older run is not part of the ordinary app.
plain_project() {
  local try
  for try in 1 2 3 4; do plain_project_once && return 0; sleep 1; done
  return 1
}
plain_project_once() {
  "$PYTHON" - <<'PY'
import pathlib, plistlib, re, subprocess, sys
project = pathlib.Path("SpektraLab.xcodeproj/project.pbxproj").read_text()
gift = re.compile(r"ZhupipiHand|greeting-font|Info-greeting\.plist|FilmLabGreeting(?:Name|Style|Font)", re.I)
if gift.search(project):
    sys.exit(1)
refs = re.findall(r'^\s*INFOPLIST_FILE\s*=\s*"?([^";]+)"?;', project, re.M)
if not refs:
    sys.exit(1)
for ref in set(refs):
    # Xcode accepts the ordinary template's "--update-feed" inside an XML comment.
    # Use Apple's parser for build templates; Expat rejects that comment.
    raw = subprocess.check_output(["/usr/bin/plutil", "-convert", "binary1", "-o", "-", "--", ref])
    info = plistlib.loads(raw)
    if gift.search(str(info)):
        sys.exit(1)
PY
}
restore_project() {
  (( restore_needed )) || return 0
  owns_lock || return 1
  echo '@@step restore'
  "$PYTHON" gen_project.py && plain_project || return 1
  restore_needed=0
}
remove_products() {
  (( private_products )) || return 0
  owns_lock || return 1
  local app
  for app in "$work"/DerivedData/Build/Products/**/FilmLab.app(N/); do
    "$LSREG" -u "$app" 2>/dev/null || true
    rm -rf "$app" || return 1
  done
  private_products=0
}
release_lock() {
  if (( heartbeat > 0 )); then
    terminate_tree "$heartbeat"
    wait "$heartbeat" 2>/dev/null || true
    heartbeat=0
  fi
  owns_lock || return 1
  rm -rf "$LOCK" || return 1
  owned=0
}

cleanup() {
  local result=$? unsafe=0
  unsetopt errexit
  trap - EXIT
  trap '' INT TERM HUP
  stop_child
  if (( owned )); then
    restore_project || unsafe=1
    remove_products || { result=1; reason='礼物应用清理失败，请查看日志。'; }
    release_lock || { result=1; reason='打包锁清理失败，请查看日志。'; }
  fi
  if [[ -n "$work" ]]; then
    [[ ! -d "$work/FilmLab.app" ]] || "$LSREG" -u "$work/FilmLab.app" 2>/dev/null || true
    rm -rf "$work" || { result=1; reason='临时文件清理失败，请查看日志。'; }
  fi
  [[ -z "$probe" ]] || rm -f "$probe" || { result=1; reason='保存文件夹清理失败。'; }

  if [[ -n "$PYTHON" ]] && ! plain_project; then unsafe=1; fi
  if (( unsafe )); then
    result=1
    reason='警告：普通工程未能恢复或校验失败，请先检查工程再打包。'
  fi
  [[ -z "$stage" ]] || finish_stage
  local total=$(( SECONDS - total_start ))
  print -r -- "@@time total $total"
  print -r -- "耗时（秒） 准备 ${times[prepare]:-—}，构建 ${times[build]:-—}，签名 ${times[sign]:-—}，公证 ${times[notarize]:-—}，制盘 ${times[dmg]:-—}，总计 $total。"
  if (( result == 0 )) && [[ -n "$final" ]]; then
    # A test gift (ad-hoc or not notarized) is announced as such; the app must not call it ready.
    [[ -z "$suffix" ]] || print -r -- "@@test $final"
    print -r -- "@@done $final"
  else
    print -r -- "@@fail $reason"
    (( result != 0 )) || result=1
  fi
  exit $result
}
trap cleanup EXIT
trap on_signal INT TERM HUP
# The app force-quit closes our output pipe: leave through the EXIT trap, never die silently on SIGPIPE.
trap 'exit 141' PIPE

mkdir -p build/gift build/dist && mkdir -p -m 700 "$CACHE" || fail '无法创建打包目录。'
LOG="$HERE/build/gift/$(date +%Y%m%d-%H%M%S)-$$.log"
(setopt noclobber; : > "$LOG") || fail '无法创建打包日志。'
exec </dev/null > >(trap '' INT TERM HUP; exec tee -a "$LOG") 2>&1
print -r -- "Log: $LOG"
echo '@@step prepare'

for candidate in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
  if [[ -x "$candidate" ]] && "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
    PYTHON="$candidate"; break
  fi
done
[[ -n "$PYTHON" ]] || fail '需要 Python 3.10 或更新版本，请先安装 Homebrew Python。'
# Leftovers of a gift process that died without its trap (a kill -9 or a power cut): its work folder (about 1 GB)
# names its owner in `pid`. A folder with no pid yet is only swept when it is old.
for stale in "$HERE"/build/gift/work.*(N/); do
  owner=$(<"$stale/pid" 2>/dev/null) || { [[ -n "$(find "$stale" -maxdepth 0 -mmin +30 2>/dev/null)" ]] && rm -rf "$stale"; continue; }
  kill -0 "$owner" 2>/dev/null || { "$LSREG" -u "$stale/FilmLab.app" 2>/dev/null; rm -rf "$stale"; }
done
work=$(mktemp -d "$HERE/build/gift/work.XXXXXX") || fail '无法创建临时目录。'
print -r -- $$ > "$work/pid"
app="$work/FilmLab.app"
BUILT="$work/DerivedData/Build/Products/Release-maccatalyst/FilmLab.app"
repo=$(git rev-parse --show-toplevel) || fail '找不到项目代码。'

# Hash the working files themselves, including untracked inputs. No project diff or
# mtime can distinguish all the products that gen_project.py can compile.
read_key() {
  local key
  VERSION=$(awk '$1 == "MARKETING_VERSION" && $2 == "=" {gsub(/[;"]/, "", $3); print $3; exit}' \
    SpektraLab.xcodeproj/project.pbxproj) || return 1
  [[ -n "$VERSION" ]] || return 1
  [[ -n "${XCODE_ID:-}" ]] || XCODE_ID=$(xcodebuild -version 2>&1 | tr '\n' ' ')
  key=$("$PYTHON" - "$repo" "$FONT" "$PLACEHOLDER" "$VERSION" "recipe: greeting-style=A font-name=ZhupipiHand-Regular configuration=Release destination=macOS,variant=Mac-Catalyst" "xcode: $XCODE_ID" <<'PY'
import hashlib, os, pathlib, subprocess, sys
repo, font = map(pathlib.Path, sys.argv[1:3])
def git(*args):
    return subprocess.check_output(["git", "-C", str(repo), *args])
digest = hashlib.sha256()
changes = hashlib.sha256()
def field(data):
    digest.update(len(data).to_bytes(8, "big"))
    digest.update(data)
def add_file(label, path):
    field(label)
    if not path.exists() and not path.is_symlink():
        field(b"missing")
        return
    content = hashlib.sha256()
    with path.open("rb") as f:
        st = os.fstat(f.fileno())
        changes.update(f"{st.st_dev}/{st.st_ino}/{st.st_ctime_ns}\n".encode())
        for block in iter(lambda: f.read(1024 * 1024), b""):
            content.update(block)
    field(content.digest())
for value in (b"gift-base-v2", git("rev-parse", "HEAD").strip(), *map(os.fsencode, sys.argv[3:]),
              os.fsencode(os.environ.get("SPK_SOURCE_REVISION", ""))):
    field(value)
paths = git("ls-files", "-co", "--exclude-standard", "-z", "--", "app/SpektraLab", "engine",
            "vendor", ":(exclude)app/SpektraLab/tools/**").split(b"\0")
for label in sorted(set(paths) - {b""}):
    add_file(label, repo / os.fsdecode(label))
# The generator also links the local prebuilt archive and bundles its resources.
built = repo / "app/SpektraLab/build/engine-macosx"
for path in [built / "libspektralab_engine.a", *sorted((built / "EngineResources").rglob("*"))]:
    if not path.is_dir():
        add_file(os.fsencode(path.relative_to(repo)), path)
add_file(b"generator-logs-config", repo / "app/SpektraLab/logs.local")
add_file(b"gift-font", font)
print(digest.hexdigest(), changes.hexdigest())
PY
  ) || return 1
  base="$CACHE/${key%% *}"
  # The cache identity uses contents. The separate change stamp also catches an
  # edit reverted during this build, without invalidating future identical builds.
  input_stamp=${key##* }
}
verify_app() {
  "$PYTHON" - "$1" "$2" "${FONT:t}" "$VERSION" <<'PY'
import pathlib, plistlib, sys, unicodedata
app, name, font, version = sys.argv[1:]
contents = pathlib.Path(app) / 'Contents'
with (contents / 'Info.plist').open('rb') as f:
    info = plistlib.load(f)
if (info.get('FilmLabGreetingName') != name or info.get('FilmLabGreetingStyle') != 'A'
        or info.get('FilmLabGreetingFontFile') != font
        or not (contents / 'Resources' / font).is_file()):
    sys.exit(1)
if (info.get('CFBundleShortVersionString') != version or not version
        or len(version) >= 80 or version.startswith('.')
        or any(c in '/:' or unicodedata.category(c).startswith('C') for c in version)):
    sys.exit(1)
PY
}
cache_ready() { [[ -f "$base/done" && -d "$base/FilmLab.app" ]]; }
copy_cached() {
  # Pruning renames an entry before deleting it. If that races ditto, discard the
  # private copy and look up the key again. The marker identifies this publication.
  local marker copy_rc=0
  marker=$(cat "$base/done" 2>/dev/null) || return 1
  run ditto "$base/FilmLab.app" "$app" || copy_rc=$?
  if [[ -z "$marker" || "$(cat "$base/done" 2>/dev/null)" != "$marker" ]]; then
    rm -rf "$app" || fail '临时应用清理失败。'
    return 1
  fi
  (( copy_rc == 0 )) || fail '应用复制失败，请查看日志。'
}
prune_bases() {
  local marker old kept=1
  # Always keep the just-published entry, including when timestamps tie.
  for marker in "$CACHE"/*/done(N.om); do
    old=${marker:h}
    [[ "$old" != "$base" && ${old:t} =~ '^[0-9a-f]{64}$' ]] || continue
    if (( kept < 2 )); then kept=$(( kept + 1 )); continue; fi
    mv "$old" "$work/evicted-${old:t}" || return 1
    rm -rf "$work/evicted-${old:t}" || return 1
  done
}
reap_stale() {
  # Serialize competing gift waiters on the stale directory's inode. Recheck its age
  # and identity before renaming it out of the way. Never delete a live owner's lock.
  "$PYTHON" - "$LOCK" "$work" <<'PY'
import fcntl, os, pathlib, re, sys, time, uuid
lock = pathlib.Path(sys.argv[1])
try:
    fd = os.open(lock, os.O_RDONLY | os.O_DIRECTORY)
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    st = os.fstat(fd)
    if not os.path.samestat(st, lock.stat()):
        sys.exit(0)
    dead_gift = False
    try:
        owner = re.match(r'pid (\d+) since \S+( gift \d+)?', (lock / 'who').read_text())
        if owner:
            os.kill(int(owner[1]), 0)
            sys.exit(0)
    except ProcessLookupError:
        dead_gift = bool(owner[2])
    except FileNotFoundError:
        pass
    if not dead_gift and time.time() - st.st_mtime <= 1500:
        sys.exit(0)
    if not os.path.samestat(st, lock.stat()):
        sys.exit(0)
    os.rename(lock, pathlib.Path(sys.argv[2]) / ('stale-' + uuid.uuid4().hex))
except (FileNotFoundError, BlockingIOError, PermissionError):
    pass
PY
}
take_lock() {
  acquiring=1
  if mkdir "$LOCK" 2>/dev/null; then
    if ! print -r -- "$TOKEN" > "$LOCK/who"; then
      rm -f "$LOCK/who"; rmdir "$LOCK"
      fail '无法写入打包锁。'
    fi
    owned=1
    (
      trap 'exit 0' INT TERM HUP
      while [[ "$(cat "$LOCK/who" 2>/dev/null)" == "$TOKEN" ]] && kill -0 $$ 2>/dev/null; do
        touch "$LOCK"
        sleep 10 &
        wait $!
      done
    ) >/dev/null 2>&1 &
    heartbeat=$!
  fi
  acquiring=0
  (( interrupted )) && on_signal
  (( owned ))
}

# An interrupted older generator may have left the ordinary project personalized.
# Repair it under the same lock, even on a cache hit or an invalid new request.
while ! plain_project; do
  if take_lock; then
    if ! plain_project; then
      restore_needed=1
      restore_project || fail '警告：普通工程恢复失败，请先检查工程。'
    fi
    release_lock || fail '打包锁清理失败。'
  else
    echo '@@step wait'
    reap_stale || fail '无法检查打包锁。'
    run sleep 2 || fail '等待打包中断。'
  fi
done
# Usage: filmlab_gift.sh NAME [--out-dir DIR]. No option keeps the original build/dist behaviour.
OUT_DIR=''
if [[ $# == 3 && "$2" == --out-dir ]]; then
  [[ -n "$3" ]] || fail '请选择保存安装盘的文件夹。'
  OUT_DIR=${3:a}
  set -- "$1"
fi
[[ $# == 1 ]] || fail '用法：filmlab_gift.sh 名字 [--out-dir 文件夹]'
if [[ -n "$OUT_DIR" ]]; then
  [[ "$OUT_DIR" != *$'\n'* && "$OUT_DIR" != *$'\r'* ]] || fail '保存路径中有换行，请重新选择。'
  [[ -d "$OUT_DIR" && -w "$OUT_DIR" && -x "$OUT_DIR" ]] || fail '保存文件夹不存在或无法写入，请重新选择。'
  # Probe an actual write too: permissions/ACLs and a full disk can disagree with -w.
  probe=$(mktemp "$OUT_DIR/.filmlab-gift-check.XXXXXX") || fail '无法写入保存文件夹，请重新选择。'
  rm -f "$probe" || fail '无法清理保存文件夹中的临时文件，请重新选择。'
  probe=''
fi
NAME=$("$PYTHON" - "$1" <<'PY'
import sys, unicodedata
raw = sys.argv[1]
name = raw.strip()
bad = set("<>&$\\/:")
if (not name or name.startswith('.') or len(name) > 60
        or len(name.encode('utf-8')) > 180
        or any(c in bad or (unicodedata.category(c).startswith('C') and c not in '\u200c\u200d') for c in raw)):
    sys.exit(1)
print(name)
PY
) || fail '名字请用六十字以内的文字，避开路径和特殊符号。'
source tools/filmlab_signing.zsh || fail '无法读取签名设置。'
identity='' suffix='' sign_kind=developer-id
if [[ ${FL_ADHOC:-0} == 1 ]]; then
  suffix=-adhoc sign_kind=ad-hoc
else
  identity=$(fl_identity) && [[ -n "$identity" ]] || fail '钥匙串里找不到开发者签名证书。'
  [[ ${FL_NOTARIZE:-1} != 0 ]] || suffix=-未公证
fi

waited=0
base=''
while true; do
  # Recheck under the lock before building: another job may have just published.
  was_locked=0
  [[ -d "$LOCK" ]] && was_locked=1
  if [[ -z "$base" ]] || (( ! was_locked )); then
    read_key || { [[ -d "$LOCK" ]] || fail '无法读取工程版本或代码状态。'; base=''; }
  fi
  if [[ -n "$base" ]] && cache_ready && copy_cached; then break; fi
  if (( was_locked )) && [[ ! -d "$LOCK" ]]; then continue; fi
  if (( ! was_locked )) && take_lock; then
    read_key || fail '无法读取工程版本或代码状态。'
    if ! cache_ready; then
      # A new source may predate its entry in the generated ordinary project.
      # Normalize before measuring the build so our required restore is byte-stable.
      restore_needed=1
      restore_project || fail '警告：普通工程准备失败，请先检查工程。'
      read_key || fail '无法读取普通工程的构建文件。'
    fi
    # Another builder can publish between the lock-free check and mkdir.
    if cache_ready; then
      copy_cached || fail '无法读取礼物底包。'
      release_lock || fail '打包锁清理失败。'
      break
    fi
    [[ ! -e "$base" ]] || fail '礼物底包不完整，请查看日志。'
    [[ -f "$FONT" ]] || fail '找不到猪屁屁手写体字体文件。'
    finish_stage
    begin_stage build
    before=$base before_stamp=$input_stamp
    # Keep the greeting project, derived plists and font private. Match the directory
    # depth used by the generated project's relative engine and vendor references.
    private="$work/project/app/SpektraLab"
    mkdir -p "$private/build" && cp gen_project.py "$private/" || fail '无法准备礼物工程。'
    for input in Sources Resources SampleSources Info.plist logs.local; do
      [[ ! -e "$HERE/$input" ]] || ln -s "$HERE/$input" "$private/$input" || fail '无法连接工程文件。'
    done
    ln -s "$repo/engine" "$work/project/engine" && ln -s "$repo/vendor" "$work/project/vendor" &&
      ln -s "$HERE/build/engine-macosx" "$private/build/engine-macosx" || fail '无法连接引擎文件。'
    # Arm before launching: even a partial generator failure takes the EXIT restore path.
    restore_needed=1 private_products=1
    run "$PYTHON" "$private/gen_project.py" --greeting-name "$PLACEHOLDER" --greeting-style A \
      --greeting-font "$FONT" --greeting-font-name ZhupipiHand-Regular || fail '礼物工程准备失败，请查看日志。'
    run xcodebuild -project "$private/SpektraLab.xcodeproj" -scheme SpektraLab -configuration Release \
      -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath "$work/DerivedData" build \
      || fail '应用打包失败，请查看日志。'
    read_key && [[ "$base" == "$before" && "$input_stamp" == "$before_stamp" ]] \
      || fail '构建时工程文件有变化，请重新打包。'
    restore_project || fail '警告：普通工程恢复失败，请先检查工程。'
    verify_app "$BUILT" "$PLACEHOLDER" || fail '底包名字、字体或版本校验失败。'
    mkdir "$work/base" && run ditto "$BUILT" "$work/base/FilmLab.app" || fail '底包保存失败。'
    remove_products || fail '礼物应用清理失败，请查看日志。'
    run ditto "$work/base/FilmLab.app" "$app" || fail '应用复制失败，请查看日志。'
    read_key && [[ "$base" == "$before" ]] || fail '构建时工程文件有变化，请重新打包。'
    if ! cache_ready; then
      [[ ! -e "$base" ]] || fail '礼物底包不完整，请查看日志。'
      print -r -- "$TOKEN" > "$work/base/done" && mv "$work/base" "$base" || fail '底包保存失败。'
    fi
    prune_bases || fail '旧底包清理失败。'
    release_lock || fail '打包锁清理失败。'
    finish_stage
    break
  fi
  if (( waited == 0 )); then echo '@@step wait'; fi
  (( waited % 30 == 0 )) && echo '正在等其他打包完成…'
  reap_stale || fail '无法检查打包锁。'
  run sleep 2 || fail '等待打包中断。'
  waited=$(( waited + 2 ))
done
if [[ -n "$stage" ]]; then
  finish_stage
  stage=build
  finish_stage 0 cached
fi

begin_stage sign
run "$PYTHON" -c '
import pathlib, plistlib, sys
path = pathlib.Path(sys.argv[1])
raw = path.read_bytes()
info = plistlib.loads(raw)
info["FilmLabGreetingName"] = sys.argv[2]
fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
path.write_bytes(plistlib.dumps(info, fmt=fmt, sort_keys=False))
' "$app/Contents/Info.plist" "$NAME" || fail '礼物名字写入失败。'
verify_app "$app" "$NAME" || fail '礼物名字、字体或版本校验失败。'

# Run shared shell functions in a supervised zsh so cancellation reaches their children.
signing() {
  run /bin/zsh -c 'source tools/filmlab_signing.zsh || exit 1; "$@"' gift "$@"
}
# Pin the already resolved identity. Losing it now makes codesign fail instead of
# letting the shared helper switch a distribution job to ad-hoc.
run /bin/zsh -c 'source tools/filmlab_signing.zsh || exit 1
  gift_identity=$2
  fl_identity() { print -r -- "$gift_identity"; }
  fl_sign_app "$1" && [[ "$FL_SIGNED_WITH" == "$3" ]]' gift "$app" "$identity" "$sign_kind" \
  || fail '应用签名失败，请检查签名证书。'
finish_stage
if [[ ${FL_ADHOC:-0} != 1 && ${FL_NOTARIZE:-1} != 0 ]]; then
  stage=notarize started=$SECONDS
  signing fl_notary_ready || fail '无法使用公证凭据，请检查钥匙串和网络。'
  run ditto -c -k --keepParent "$app" "$work/FilmLab.zip" || fail '公证文件准备失败。'
  echo '@@step notarize'
  signing fl_notarize "$work/FilmLab.zip" "${LOG%.log}-notary" || fail '应用公证失败，请查看日志。'
  signing fl_staple "$app" || fail '应用公证凭证保存或校验失败。'
  finish_stage
else
  stage=notarize
  finish_stage 0 skipped
fi

begin_stage dmg
# The app carries the stapled ticket, so first launch works offline. The signed DMG container needs none.
run env FL_GIFT_PRESIGNED=1 FL_NOTARIZE_DMG=0 /bin/zsh tools/filmlab_dmg.sh "$app" "$work/installer.dmg" \
  || fail '安装盘制作失败，请查看日志。'
run hdiutil verify "$work/installer.dmg" || fail '安装盘校验失败，请查看日志。'
plain_project || fail '警告：普通工程校验失败，安装盘未发布。'
# A same-volume hard link publishes the verified bytes atomically. Other volumes or
# filesystems without hard links get the original exclusive-copy behaviour.
run "$PYTHON" -c '
import errno, os, pathlib, shutil, signal, sys
def stop(signum, frame):
    raise SystemExit(128 + signum)
signal.signal(signal.SIGTERM, stop)
source, folder = map(pathlib.Path, sys.argv[1:3])
stem, suffix = sys.argv[3:5]
number = 1
link = True
while True:
    target = folder / (stem + (f" {number}" if number > 1 else "") + suffix + ".dmg")
    try:
        if link:
            try:
                os.link(source, target)
            except OSError as e:
                if e.errno not in (errno.EXDEV, errno.ENOTSUP, errno.EPERM, errno.EACCES, errno.EMLINK, errno.ENOSYS):
                    raise
                link = False
                continue
        else:
            output = target.open("xb")
            try:
                with output, source.open("rb") as data:
                    shutil.copyfileobj(data, output)
            except BaseException:
                target.unlink(missing_ok=True)
                raise
    except FileExistsError:
        number += 1
        continue
    print(target)
    break
' "$work/installer.dmg" "${OUT_DIR:-$HERE/build/dist}" "FilmLab-$VERSION-$NAME" "$suffix" > "$work/output-path" \
  || fail '安装盘保存失败，请查看日志。'
final=$(<"$work/output-path")
[[ -s "$final" ]] || fail '找不到已保存的安装盘。'
finish_stage
exit 0
