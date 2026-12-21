#!/bin/zsh
# filmlab_release.sh — make one FilmLab release on this Mac: the app at a version, signed (Developer ID when the
# keychain has it), notarized and stapled (when the FilmLab-notary profile exists), the DMG, the update zip, its
# EdDSA signature and the feeds. Everything lands in build/release/<version>/. It PUBLISHES NOTHING: no GitHub
# release, no push, no upload. At the end it prints the command the owner may run to publish.
#
#   zsh tools/filmlab_release.sh <version> <build> <notes.txt>
#       version  what people see, e.g. 2.6.0 (CFBundleShortVersionString)
#       build    a whole number higher than every earlier release's (CFBundleVersion), e.g. 3
#       notes    a few short lines of plain Chinese, one change per line; shown in the update window as they are
#                the same lines go into ReleaseHistory.json before building; add sibling files such as
#                release-notes-2.8.0.zh-Hant.txt, .en.txt or .ja.txt for the other languages
#                commit ReleaseHistory.json with the release; a local test never writes it
#
#   Options (environment):
#     FL_ADHOC=1            sign ad-hoc even if the Developer ID identity is there (a local test)
#     FL_NOTARIZE=0         do not notarize (a local test); otherwise a missing profile stops the release
#     FL_KEY_FILE=<file>    sign the update with a key file instead of the keychain's key (tests only)
#     MIRROR=<u>            mirror origin; defaults to FilmLab's Hong Kong OSS bucket
#     FL_DOWNLOAD_BASE=<u>  override the enclosure's download directory (tests: a local server)
#     FL_SKIP_BUILD=1       package the last built product (same version, build and notes; a real release records them)
#     FL_APP=<app>          package this app instead of building (same checks as FL_SKIP_BUILD)
#     FL_SKIP_DMG=1         no DMG (a local test of the update archive only)
#
#   Two feeds (2026-12-21, the owner: "这个版本后的更新就不要往老设备推送了"):
#     updates.xml  this release, read by 2.8.3 and later (FilmLabUpdateConfig.mirrorFeed / .feed).
#     appcast.xml  what apps before 2.8.3 read, frozen at one notice that sends them to laminate.one/filmlab/update
#                  (their key is gone, so they cannot install any later release in place). It is
#                  tools/legacy-appcast.xml, made once by the 2.8.3 release from tools/legacy-update-notice.txt with
#                  that release's zip on GitHub; every release attaches it unchanged, since 2.6.0-2.8.1 read the latest
#                  GitHub release's appcast.xml.
set -euo pipefail
HERE=${0:A:h:h}
cd "$HERE"
source "$HERE/tools/filmlab_signing.zsh"
[[ $# -eq 3 ]] || { sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
VERSION=$1 BUILD=$2 NOTES=${3:A}
[[ "$VERSION" =~ '^[0-9]+(\.[0-9]+){1,2}$' ]] || { echo "Version must look like 2.6.0" >&2; exit 1; }
[[ "$BUILD" =~ '^[0-9]+$' ]] || { echo "Build must be a whole number" >&2; exit 1; }
[[ -s "$NOTES" ]] || { echo "No notes at $NOTES" >&2; exit 1; }
TAG="filmlab-v$VERSION"
MIRROR=${MIRROR:-"https://filmlab-releases.oss-cn-hongkong.aliyuncs.com"}
MIRROR=${MIRROR%/}
MIRROR_RELEASE="$MIRROR/releases/$TAG"
BASE=${FL_DOWNLOAD_BASE:-"$MIRROR_RELEASE"}
OUT=${FL_OUT:-"$HERE/build/release/$VERSION"}
PRODUCT=${FL_APP:-"$HERE/build/DerivedData/Build/Products/Release-maccatalyst/FilmLab.app"}
[[ -n "${FL_APP:-}" ]] && FL_SKIP_BUILD=1
KEYTOOL=(swift "$HERE/tools/filmlab_update_key.swift")
KEYARGS=(); [[ -n "${FL_KEY_FILE:-}" ]] && KEYARGS=(--key-file "$FL_KEY_FILE")
[[ ! -e "$OUT" ]] || { echo "$OUT already exists: remove it or choose another version" >&2; exit 1; }

# 1. The update key: the app must list the public half of the key that signs this release (FilmLabUpdateKey.publicKeys,
#    main key first, then the spare). FL_KEY_ACCOUNT=FilmLab-spare signs with the spare, only once the main key is lost:
#    that release then drops the main key and lists a new spare (FilmLabUpdateKey.swift says why).
[[ -n "${FL_KEY_ACCOUNT:-}" ]] && KEYARGS+=(--account "$FL_KEY_ACCOUNT")
PUB=$("${KEYTOOL[@]}" public "${KEYARGS[@]}") || {
  echo "No update key in this Mac's keychain. Never make a new one to get past this: the installed apps trust only" >&2
  echo "the keys in Sources/Mac/Update/FilmLabUpdateKey.swift. Import the main key from the password manager." >&2
  exit 1; }
KEYSRC="$HERE/Sources/Mac/Update/FilmLabUpdateKey.swift"
INAPP=($(awk '/static let publicKeys/ { on = 1 }
  on { line = $0; while (match(line, /"[A-Za-z0-9+\/=]+"/)) { print substr(line, RSTART + 1, RLENGTH - 2); line = substr(line, RSTART + RLENGTH) } }
  on && /\]/ { exit }' "$KEYSRC"))
if [[ -z "${FL_KEY_FILE:-}" ]] && (( ! ${INAPP[(Ie)$PUB]} )); then
  echo "The keychain's key ($PUB) is not one the app trusts (${INAPP[*]:-none}, in ${KEYSRC#$HERE/}):" >&2
  echo "refusing to sign with a key the installed apps would refuse." >&2
  exit 1
fi
echo "Update key: $PUB (${INAPP[(Ie)$PUB]} of ${#INAPP} the app trusts)."

# 2. Bundle the notes, then build this version. Only a real release writes the tracked history: a local test puts
#    its entry into a private copy, and everything checked and signed from here on is a private copy of the app.
HISTORY="$HERE/Resources/ReleaseHistory.json"
local_test=0
[[ -n "${FL_KEY_FILE:-}" || ${FL_ADHOC:-0} == 1 || ${FL_NOTARIZE:-1} == 0 ]] && local_test=1
# release_history merge|verify <ReleaseHistory.json>: put this version's entry in from the notes files, or refuse a
# file whose entry for this version and build is not exactly what those files say.
release_history() {
  python3 - "$1" "$2" "$VERSION" "$BUILD" "$NOTES" <<'PY'
import datetime, json, sys
from pathlib import Path

mode, history, version, build, source = sys.argv[1:]
history, source = Path(history), Path(source)

def lines(path):
    return [line.strip() for line in path.read_text(encoding='utf-8-sig').splitlines() if line.strip()]

languages = ('zh-Hans', 'zh-Hant', 'en', 'ja')
notes = {'zh-Hans': lines(source)}
if not notes['zh-Hans']:
    raise SystemExit(f'No release note lines in {source}')
for language in languages[1:]:
    sibling = source.with_name(f'{source.stem}.{language}{source.suffix}')
    if sibling.is_file() and (translated := lines(sibling)):
        notes[language] = translated

if not history.is_file():
    raise SystemExit(f'Missing release history: {history}')
entries = json.loads(history.read_text(encoding='utf-8'))
previous = next((entry for entry in entries if entry['version'] == version), None)

if mode == 'verify':
    if previous is None:
        raise SystemExit(f'No release notes for {version} in {history}')
    if previous.get('build') != build or previous.get('notes') != notes:
        raise SystemExit(f'{history} has other notes for {version} ({build}) than {source} and its siblings: '
                         'build again, or pass the notes the app was built with')
    print(f"Bundled release notes for {version}: {', '.join(l for l in languages if l in notes)}")
    if missing := [l for l in languages if l not in notes]:
        print(f"Warning: missing release note languages: {', '.join(missing)}", file=sys.stderr)
else:
    date = previous['date'] if previous else datetime.date.today().isoformat()
    entries = [entry for entry in entries if entry['version'] != version]
    entries.append(dict(version=version, build=build, date=date, notes=notes))
    entries.sort(key=lambda entry: tuple(map(int, entry['version'].split('.'))), reverse=True)
    history.write_text(json.dumps(entries, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
PY
}
project_needs_restore=0
restore_project() {
  if [[ $project_needs_restore == 1 ]]; then
    python3 gen_project.py >/dev/null || echo "Could not restore the ordinary project: run python3 gen_project.py" >&2
    project_needs_restore=0
  fi
}
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/filmlab-release.XXXXXXXX")
cleanup_release() {
  restore_project
  rm -rf "$STAGE"
}
trap cleanup_release EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
cp "$HISTORY" "$STAGE/ReleaseHistory.json"
release_history merge "$STAGE/ReleaseHistory.json"
if [[ ${FL_SKIP_BUILD:-0} != 1 ]]; then
  if [[ $local_test == 0 ]]; then release_history merge "$HISTORY"; fi
  project_needs_restore=1
  python3 gen_project.py --version "$VERSION" --build "$BUILD"
  zsh tools/filmlab_build.sh
  restore_project
fi
# The shared product can be rebuilt by anyone at any moment: copy it first, then look only at the copy.
ditto "$PRODUCT" "$STAGE/FilmLab.app"
INFO="$STAGE/FilmLab.app/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")" == "$VERSION" &&
   "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO")" == "$BUILD" ]] ||
  { echo "The built app is not $VERSION ($BUILD)" >&2; exit 1; }
# A local test's build never saw its entry (the tracked file was left alone): the staged app gets it here.
if [[ $local_test == 1 ]]; then cp "$STAGE/ReleaseHistory.json" "$STAGE/FilmLab.app/Contents/Resources/ReleaseHistory.json"; fi
# The app to be signed must carry these very notes: a build made before they were revised is refused, not shipped stale.
release_history verify "$STAGE/FilmLab.app/Contents/Resources/ReleaseHistory.json"
# Packaging a build made earlier: a real release records the entry now, if the history lost it.
if [[ ${FL_SKIP_BUILD:-0} == 1 && $local_test == 0 ]]; then release_history merge "$HISTORY"; fi
mkdir -p "$OUT/notary"
ditto "$STAGE/FilmLab.app" "$OUT/FilmLab.app"
APP="$OUT/FilmLab.app"
INFO="$APP/Contents/Info.plist"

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

# 5. The feeds (Sparkle's format), one item each: updates.xml for this release; appcast.xml, the frozen notice for
#    apps before 2.8.3 (the header says why).
write_feed() {
python3 - "$1" "$VERSION" "$BUILD" "$2" "$LENGTH" "$SIG" "$MINSYS" "$3" <<'PY'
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
}
write_feed "$OUT/updates.xml" "$BASE/FilmLab-$VERSION.zip" "$NOTES"
LEGACY="$HERE/tools/legacy-appcast.xml"
if [[ -f "$LEGACY" ]]; then
  cp "$LEGACY" "$OUT/appcast.xml"
else
  write_feed "$OUT/appcast.xml" "https://github.com/xiaoxu777/FilmLab/releases/download/$TAG/FilmLab-$VERSION.zip" \
    "$HERE/tools/legacy-update-notice.txt"
  if [[ $FL_SIGNED_WITH == developer-id && $NOTARIZED == yes && -z "${FL_DOWNLOAD_BASE:-}" ]]; then
    cp "$OUT/appcast.xml" "$LEGACY"
    echo "Made ${LEGACY#$HERE/}, the notice apps before 2.8.3 read: commit it with this release." >&2
  fi
fi

# 6. The DMG (filmlab_dmg.sh signs, notarizes and staples it the same way).
if [[ ${FL_SKIP_DMG:-0} != 1 ]]; then
  zsh tools/filmlab_dmg.sh "$APP" "$OUT/FilmLab-$VERSION.dmg"
fi

echo
echo "Release $VERSION ($BUILD) is ready in $OUT — signed: $FL_SIGNED_WITH, notarized: $NOTARIZED. Nothing was published."
echo "For publication, the controller must commit the updated Resources/ReleaseHistory.json with the release."
ls -l "$OUT"
assets=("FilmLab-$VERSION.zip")
[[ ${FL_SKIP_DMG:-0} == 1 ]] || assets+=("FilmLab-$VERSION.dmg")
checksums=$(cd "$OUT" && /usr/bin/shasum -a 256 "${assets[@]}")
verify_args=()
release_args=()
for asset in "${assets[@]}"; do
  verify_args+=(--remote-name "$MIRROR_RELEASE/$asset")
  release_args+=("$OUT/$asset")
done
release_args+=("$OUT/updates.xml" "$OUT/appcast.xml")
cat <<EOF

To publish (the owner, when ready; this script never does it):
1. In the OSS web console, upload ${(j: and :)assets} to releases/$TAG/ in $MIRROR.
2. Verify the public files with anonymous downloads and SHA-256:
   ( verify_dir=\$(mktemp -d) && cd "\$verify_dir" &&
     curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' ${(j: :)${(@q)verify_args}} &&
     printf '%s\n' ${(q)checksums} | /usr/bin/shasum -a 256 -c - )
3. Create the GitHub release:
   gh release create $TAG -R xiaoxu777/FilmLab --title "FilmLab $VERSION" --notes-file ${(q)NOTES} ${(j: :)${(@q)release_args}}
4. In the OSS web console, upload updates.xml and appcast.xml to the mirror root last, with Cache-Control: no-cache.
   $MIRROR/updates.xml   (2.8.3 and later)
   $MIRROR/appcast.xml   (the frozen notice for older apps; the same file every release)
5. Check that GitHub's feeds serve them; its cache can keep an old feed for an hour or so:
   curl -sL https://github.com/xiaoxu777/FilmLab/releases/latest/download/updates.xml | grep -E 'sparkle:(version|shortVersionString)'
   curl -sL https://github.com/xiaoxu777/FilmLab/releases/latest/download/appcast.xml | grep laminate.one/filmlab/update
6. Only then, in the OSS web console, delete the older releases/filmlab-v* folders from the mirror.
   Keep releases/$TAG/, updates.xml, appcast.xml and every other project's folders. GitHub releases stay.
EOF
