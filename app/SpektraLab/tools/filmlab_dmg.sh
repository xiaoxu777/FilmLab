#!/bin/zsh
# filmlab_dmg.sh — packages an installed app; stages the artwork and Finder metadata without opening a window.
# Usage: tools/filmlab_dmg.sh [app-path] [output.dmg]
set -euo pipefail
HERE=${0:A:h:h}
[[ $# -le 2 ]] || { echo "Usage: $0 [app-path] [output.dmg]" >&2; exit 1; }
APP=${1:-/Applications/FilmLab.app}
APP=${APP:A}
[[ -d "$APP" && -f "$APP/Contents/Info.plist" ]] || { echo "No app at $APP" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
[[ -n "$VERSION" && "$VERSION" != */* && "$VERSION" != *$'\n'* ]] || { echo "Invalid app version" >&2; exit 1; }
DEST=${2:-$HERE/build/dist/FilmLab-$VERSION.dmg}
DEST=${DEST:A}
[[ "$DEST" != "$APP" && "$DEST" != "$APP"/* ]] || { echo "Output must be outside the installed app" >&2; exit 1; }
mkdir -p "${DEST:h}"
# Leftovers of an earlier run killed without its trap: detach what it mounted, delete its folder.
for stale in "${TMPDIR:-/tmp}"/filmlab-dmg.*(N/); do
  owner=$(<"$stale/pid" 2>/dev/null) || continue
  kill -0 "$owner" 2>/dev/null && continue
  for mounted in "$stale"/mounts/*(DN/); do hdiutil detach "$mounted" -quiet 2>/dev/null || hdiutil detach "$mounted" -force -quiet 2>/dev/null; done
  rm -rf "$stale"
done
WORK=$(mktemp -d "${TMPDIR:-/tmp}/filmlab-dmg.XXXXXX")
print -r -- $$ > "$WORK/pid"
STAGE="$WORK/stage"
MOUNTS="$WORK/mounts"
OUTPUT_WORK=""
cleanup() {
  local result=$? mounted
  trap - EXIT INT TERM
  # -mountrandom only creates children here. This also covers a signal
  # between a successful attach and the return of its mount point.
  for mounted in "$MOUNTS"/*(DN/); do
    if [[ $(stat -f %d "$mounted") != $(stat -f %d "$MOUNTS") ]]; then
      hdiutil detach "$mounted" -quiet || { sleep 2; hdiutil detach "$mounted" -quiet; } || hdiutil detach "$mounted" -force -quiet || { echo "无法卸载，临时目录保留在 $WORK" >&2; exit 1; }
    fi
  done
  rm -rf "$WORK"
  [[ -z "$OUTPUT_WORK" ]] || rm -rf "$OUTPUT_WORK"
  exit $result
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 141' PIPE
mkdir -p "$STAGE/.background" "$MOUNTS"
VOL=FilmLab
PLIST="$APP/Contents/Info.plist"
NAME=$(/usr/libexec/PlistBuddy -c 'Print :FilmLabGreetingName' "$PLIST" 2>/dev/null || true)
typeset -a artwork_args=()
if [[ -n "$NAME" ]]; then
  VOL="FilmLab · $NAME"
  FONT=$(/usr/libexec/PlistBuddy -c 'Print :FilmLabGreetingFontFile' "$PLIST")
  [[ -n "$FONT" && "$FONT" != */* && -f "$APP/Contents/Resources/$FONT" ]] || {
    echo "安装包缺少手写字体" >&2; exit 1
  }
  artwork_args=(--name "$NAME" --font "$APP/Contents/Resources/$FONT")
fi
echo "绘制安装背景"
swift "$HERE/tools/filmlab_dmg_background.swift" "$WORK/background.png" "$WORK/background@2x.png" "${artwork_args[@]}"
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$STAGE/.background/background.tiff"
echo "复制应用"
ditto "$APP" "$STAGE/FilmLab.app"
# Signing (round 6, tools/filmlab_signing.zsh): the copy packed here is signed with the Developer ID identity when
# the keychain has it (ad-hoc otherwise, as before), and notarized and stapled when the FilmLab-notary profile exists.
# A copy already signed by the team (a release's, maybe stapled) is kept as it is. FL_NOTARIZE=0 skips notarizing.
echo "检查应用签名"
source "$HERE/tools/filmlab_signing.zsh"
DMG_ID=$(fl_identity)
if [[ ${FL_GIFT_PRESIGNED:-0} == 1 ]]; then
  # A gift has already been personalized, signed and (in distribution mode)
  # stapled. Verify the staged copy; re-signing here would discard its ticket.
  codesign --verify --strict --deep "$STAGE/FilmLab.app"
  if [[ ${FL_ADHOC:-0} == 1 ]]; then
    FL_SIGNED_WITH=ad-hoc
  else
    [[ -n "$DMG_ID" && "$(fl_team_of "$STAGE/FilmLab.app")" == "$FL_TEAM" ]] || {
      echo "找不到开发者证书，或应用签名与团队不符。" >&2; exit 1
    }
    FL_SIGNED_WITH=developer-id
    if [[ ${FL_NOTARIZE:-1} != 0 ]]; then
      xcrun stapler validate "$STAGE/FilmLab.app" || { echo "应用公证凭证校验失败。" >&2; exit 1; }
    fi
  fi
elif [[ ${FL_ADHOC:-0} != 1 && "$(fl_team_of "$STAGE/FilmLab.app")" == "$FL_TEAM" ]] \
   && codesign --verify --strict --deep "$STAGE/FilmLab.app" 2>/dev/null; then
  echo "沿用应用签名"
  FL_SIGNED_WITH=developer-id
else
  fl_sign_app "$STAGE/FilmLab.app"
fi
DMG_NOTARY=no
if [[ ${FL_GIFT_PRESIGNED:-0} != 1 && $FL_SIGNED_WITH == developer-id && -n "$DMG_ID" && ${FL_NOTARIZE:-1} != 0 ]]; then
  if xcrun stapler validate "$STAGE/FilmLab.app" >/dev/null 2>&1; then
    DMG_NOTARY=ready
  elif fl_notary_ready; then
    ditto -c -k --sequesterRsrc --keepParent "$STAGE/FilmLab.app" "$WORK/FilmLab-app.zip"
    fl_notarize "$WORK/FilmLab-app.zip" "${DEST:h}/notary" && fl_staple "$STAGE/FilmLab.app" && DMG_NOTARY=ready \
      || echo "应用公证未完成" >&2
    rm -f "$WORK/FilmLab-app.zip"
  fi
fi
ln -s /Applications "$STAGE/Applications"
if [[ ${FL_DMG_PLAIN:-0} != 1 ]]; then
  echo "写入安装窗口布局"
  python3 "$HERE/tools/filmlab_dsstore.py" --volname "$VOL" --out "$STAGE/.DS_Store"
fi
ICON=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$PLIST" 2>/dev/null || true)
[[ -z "$ICON" || "$ICON" == *.icns ]] || ICON="$ICON.icns"
if [[ -n "$ICON" && "$ICON" != */* && -f "$APP/Contents/Resources/$ICON" ]]; then
  cp "$APP/Contents/Resources/$ICON" "$STAGE/.VolumeIcon.icns"
fi
echo "创建磁盘映像"
hdiutil create -srcfolder "$STAGE" -volname "$VOL" -fs HFS+ -format UDRW "$WORK/FilmLab-rw.dmg"
if [[ -f "$STAGE/.VolumeIcon.icns" ]] && command -v SetFile >/dev/null; then
  echo "设置卷图标"
  hdiutil attach "$WORK/FilmLab-rw.dmg" -nobrowse -noautoopen -noverify -mountrandom "$MOUNTS" -plist > "$WORK/attach.plist"
  MOUNT=$(python3 - "$WORK/attach.plist" <<'PYMOUNT'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    [mount] = [e["mount-point"] for e in plistlib.load(f)["system-entities"] if "mount-point" in e]
print(mount)
PYMOUNT
  )
  [[ "${MOUNT:A:h}" == "${MOUNTS:A}" && -f "$MOUNT/.VolumeIcon.icns" ]] || { echo "磁盘映像挂载位置异常" >&2; exit 1; }
  SetFile -a C "$MOUNT"
  hdiutil detach "$MOUNT" -quiet || { sleep 2; hdiutil detach "$MOUNT" -quiet; } || hdiutil detach "$MOUNT" -force
fi
echo "压缩安装包"
OUTPUT_WORK=$(mktemp -d "${DEST:h}/.filmlab-output.XXXXXX")
PACKED="$OUTPUT_WORK/${DEST:t}"
hdiutil convert "$WORK/FilmLab-rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$PACKED"
if [[ $FL_SIGNED_WITH == developer-id && -n "$DMG_ID" ]]; then
  echo "签名安装包"
  codesign --force --sign "$DMG_ID" --timestamp "$PACKED"
  codesign --verify --strict "$PACKED"
  if [[ $DMG_NOTARY == ready && ${FL_NOTARIZE_DMG:-1} != 0 ]]; then
    echo "公证安装包"
    fl_notarize "$PACKED" "${DEST:h}/notary" && fl_staple "$PACKED" \
      || echo "安装包已签名，公证未完成" >&2
  fi
fi
mv -f "$PACKED" "$DEST"
echo "已生成 $DEST"
