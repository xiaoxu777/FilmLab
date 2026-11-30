#!/bin/zsh
# Build only the helper; never regenerate or build FilmLab here.
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
HERE=${0:A:h}
PROJECT=${HERE:h:h}
DEST="$PROJECT/build/dist/FilmLab 礼物.app"
mkdir -p "$PROJECT/build/dist"
WORK=$(mktemp -d "$PROJECT/build/dist/.giftmaker.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
APP="$WORK/FilmLab 礼物.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WORK/module-cache"
xcrun swiftc -parse-as-library -O -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$WORK/module-cache" "$HERE/GiftMaker.swift" \
  -o "$APP/Contents/MacOS/GiftMaker"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Clear dict' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.filmlab.mac.giftmaker' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :CFBundleName string FilmLab 礼物' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :CFBundleDisplayName string FilmLab 礼物' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :CFBundleExecutable string GiftMaker' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :CFBundlePackageType string APPL' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :CFBundleVersion string 1' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :CFBundleShortVersionString string 1.0' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :LSMinimumSystemVersion string 14.0' "$PLIST"
# PlistBuddy's command parser treats quotes as syntax; escape the baked-in path.
ESCAPED=${PROJECT//\\/\\\\}
ESCAPED=${ESCAPED//\"/\\\"}
/usr/libexec/PlistBuddy -c "Add :FilmLabProjectPath string \"$ESCAPED\"" "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :NSAppleEventsUsageDescription string 制作安装盘需要设置访达窗口。' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :NSRemovableVolumesUsageDescription string 需要读取外置磁盘上的 FilmLab 工程。' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :NSDesktopFolderUsageDescription string 将做好的安装盘存到桌面。' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :NSHighResolutionCapable bool true' "$PLIST"
# FilmLab's own icon, from the last built or installed app; without one the helper has no icon.
ICON="$PROJECT/build/DerivedData/Build/Products/Release-maccatalyst/FilmLab.app/Contents/Resources/SpektraLab.icns"
[[ -f "$ICON" ]] || ICON=/Applications/FilmLab.app/Contents/Resources/SpektraLab.icns
if [[ -f "$ICON" ]]; then
  cp "$ICON" "$APP/Contents/Resources/FilmLab.icns"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string FilmLab.icns' "$PLIST"
fi
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
rm -rf "$DEST"
mv "$APP" "$DEST"
echo "Built $DEST"
