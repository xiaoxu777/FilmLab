#!/bin/zsh
# filmlab_release.sh — make one FilmLab release on this Mac: the app at a version, signed (Developer ID when the
# keychain has it), notarized and stapled (when the FilmLab-notary profile exists), the DMG, the update zip, its
# EdDSA signature and the appcast. Everything lands in build/release/<version>/. It PUBLISHES NOTHING: no GitHub
# release, no push, no upload. At the end it prints the command the owner may run to publish.
#
#   zsh tools/filmlab_release.sh <version> <build> <notes.txt>
#       version  what people see, e.g. 2.6.0 (CFBundleShortVersionString)
#       build    a whole number higher than every earlier release's (CFBundleVersion), e.g. 3
#       notes    a few short lines of plain Chinese, one change per line; shown in the update window as they are
#
#   Options (environment):
#     FL_ADHOC=1            sign ad-hoc even if the Developer ID identity is there (a local test)
#     FL_NOTARIZE=0         do not notarize (a local test); otherwise a missing profile stops the release
#     FL_KEY_FILE=<file>    sign the update with a key file instead of the keychain's key (tests only)
#     FL_DOWNLOAD_BASE=<u>  where the zip will be downloaded from (tests: a local server); default the GitHub release
#     FL_SKIP_BUILD=1       package the last built product as it is (must already have this version and build)
#     FL_APP=<app>          package this app instead of building (a check: it must already have this version)
#     FL_SKIP_DMG=1         no DMG (a local test of the update archive only)
set -euo pipefail
HERE=${0:A:h:h}
cd "$HERE"
source "$HERE/tools/filmlab_signing.zsh"
[[ $# -eq 3 ]] || { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
VERSION=$1 BUILD=$2 NOTES=${3:A}
[[ "$VERSION" =~ '^[0-9]+(\.[0-9]+){1,2}$' ]] || { echo "Version must look like 2.6.0" >&2; exit 1; }
[[ "$BUILD" =~ '^[0-9]+$' ]] || { echo "Build must be a whole number" >&2; exit 1; }
[[ -s "$NOTES" ]] || { echo "No notes at $NOTES" >&2; exit 1; }
TAG="filmlab-v$VERSION"
BASE=${FL_DOWNLOAD_BASE:-"https://github.com/xiaoxu777/FilmLab/releases/download/$TAG"}
OUT=${FL_OUT:-"$HERE/build/release/$VERSION"}
PRODUCT=${FL_APP:-"$HERE/build/DerivedData/Build/Products/Release-maccatalyst/FilmLab.app"}
[[ -n "${FL_APP:-}" ]] && FL_SKIP_BUILD=1
KEYTOOL=(swift "$HERE/tools/filmlab_update_key.swift")
KEYARGS=(); [[ -n "${FL_KEY_FILE:-}" ]] && KEYARGS=(--key-file "$FL_KEY_FILE")
[[ ! -e "$OUT" ]] || { echo "$OUT already exists: remove it or choose another version" >&2; exit 1; }

# 1. The update key: the app must carry the public half of the key that signs this release.
PUB=$("${KEYTOOL[@]}" public "${KEYARGS[@]}") || {
  echo "No update key yet. Make it once: swift tools/filmlab_update_key.swift generate" >&2; exit 1; }
KEYSRC="$HERE/Sources/Mac/Update/FilmLabUpdateKey.swift"
INAPP=$(sed -n 's/.*static let publicKey = "\(.*\)".*/\1/p' "$KEYSRC")
if [[ -z "$INAPP" && -z "${FL_KEY_FILE:-}" ]]; then
  sed -i '' "s|static let publicKey = \"\"|static let publicKey = \"$PUB\"|" "$KEYSRC"
  echo "Wrote the public update key into ${KEYSRC#$HERE/} (commit it with this release)."
  INAPP=$PUB
fi
if [[ -z "${FL_KEY_FILE:-}" && "$INAPP" != "$PUB" ]]; then
  echo "The app's public key ($INAPP) is not the keychain's ($PUB): refusing to sign with a key the app does not trust." >&2
  exit 1
fi

# 2. Build this version (the project is generated for it, then back to the ordinary project).
if [[ ${FL_SKIP_BUILD:-0} != 1 ]]; then
  restore() { python3 gen_project.py >/dev/null || echo "Could not restore the ordinary project: run python3 gen_project.py" >&2; }
  trap restore EXIT
  python3 gen_project.py --version "$VERSION" --build "$BUILD"
  zsh tools/filmlab_build.sh
  restore; trap - EXIT
fi
INFO="$PRODUCT/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")" == "$VERSION" &&
   "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO")" == "$BUILD" ]] ||
  { echo "The built app is not $VERSION ($BUILD)" >&2; exit 1; }
mkdir -p "$OUT/notary"
ditto "$PRODUCT" "$OUT/FilmLab.app"
APP="$OUT/FilmLab.app"

# 3. Sign, inside-out.
fl_sign_app "$APP"
NOTARIZED=no
if [[ $FL_SIGNED_WITH == developer-id && ${FL_NOTARIZE:-1} != 0 ]]; then
  fl_notary_ready || { echo "Stopped before notarizing; the signed app is in $OUT." >&2; exit 2; }
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/notary/FilmLab-app.zip"
  fl_notarize "$OUT/notary/FilmLab-app.zip" "$OUT/notary"
  fl_staple "$APP"
  rm -f "$OUT/notary/FilmLab-app.zip"
  NOTARIZED=yes
fi

# 4. The update archive and its EdDSA signature (over the zip's bytes, as Sparkle checks it).
ZIP="$OUT/FilmLab-$VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
SIG=$("${KEYTOOL[@]}" sign "$ZIP" "${KEYARGS[@]}")
"${KEYTOOL[@]}" verify "$ZIP" "$SIG" "$PUB" >/dev/null || { echo "The update signature did not verify" >&2; exit 1; }
LENGTH=$(stat -f %z "$ZIP")
MINSYS=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO" 2>/dev/null || echo 14.0)
[[ "$MINSYS" == *.*.* ]] || MINSYS="$MINSYS.0"

# 5. The appcast (Sparkle's format): this release as its one item.
python3 - "$OUT/appcast.xml" "$VERSION" "$BUILD" "$BASE/FilmLab-$VERSION.zip" "$LENGTH" "$SIG" "$MINSYS" "$NOTES" <<'PY'
import sys, html, email.utils
out, version, build, url, length, sig, minsys, notes = sys.argv[1:]
lines = [l.strip() for l in open(notes, encoding='utf-8').read().splitlines() if l.strip()]
e = html.escape
xml = f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>FilmLab</title>
    <link>https://github.com/xiaoxu777/FilmLab</link>
    <item>
      <title>FilmLab {e(version)}</title>
      <pubDate>{email.utils.formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{e(build)}</sparkle:version>
      <sparkle:shortVersionString>{e(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{e(minsys)}</sparkle:minimumSystemVersion>
      <description sparkle:format="plain-text"><![CDATA[{chr(10).join(lines).replace("]]>", "]] >")}]]></description>
      <enclosure url="{e(url)}" length="{e(length)}" type="application/octet-stream" sparkle:edSignature="{e(sig)}"/>
    </item>
  </channel>
</rss>
'''
open(out, 'w', encoding='utf-8').write(xml)
PY

# 6. The DMG (filmlab_dmg.sh signs, notarizes and staples it the same way).
if [[ ${FL_SKIP_DMG:-0} != 1 ]]; then
  zsh tools/filmlab_dmg.sh "$APP" "$OUT/FilmLab-$VERSION.dmg"
fi

echo
echo "Release $VERSION ($BUILD) is ready in $OUT — signed: $FL_SIGNED_WITH, notarized: $NOTARIZED. Nothing was published."
ls -l "$OUT"
cat <<EOF

To publish (the owner, when ready; this script never does it):
  gh release create $TAG -R xiaoxu777/FilmLab --title "FilmLab $VERSION" --notes-file "$NOTES" \\
    "$OUT/FilmLab-$VERSION.dmg" "$OUT/FilmLab-$VERSION.zip" "$OUT/appcast.xml"
Installed copies find it through https://github.com/xiaoxu777/FilmLab/releases/latest/download/appcast.xml
EOF
