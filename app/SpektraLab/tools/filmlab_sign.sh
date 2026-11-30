#!/bin/zsh
# filmlab_sign.sh — sign a FilmLab.app for distribution, inside-out (tools/filmlab_signing.zsh says how).
#   zsh tools/filmlab_sign.sh <FilmLab.app>        # Developer ID when the keychain has it, else ad-hoc
#   FL_ADHOC=1 zsh tools/filmlab_sign.sh <app>     # ad-hoc on purpose
# Signs the bundle in place: give it a copy, never /Applications/FilmLab.app or the build product others use.
set -euo pipefail
HERE=${0:A:h:h}
source "$HERE/tools/filmlab_signing.zsh"
[[ $# -eq 1 ]] || { echo "Usage: $0 <FilmLab.app>" >&2; exit 1; }
fl_sign_app "$1"
codesign -dvv "$1" 2>&1 | grep -E '^(Authority|TeamIdentifier|Timestamp|Signature|CodeDirectory)' || true
