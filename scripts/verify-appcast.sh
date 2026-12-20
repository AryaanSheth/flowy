#!/usr/bin/env zsh
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$root/scripts/package-version.sh"
version="${1:?version required}"
dmg="${2:?DMG required}"
feed="${3:?appcast required}"
build="$(sparkle_build_version "$version")"
tool="${FLOWY_SPARKLE_SIGN_UPDATE:-$root/vendor/Sparkle/bin/sign_update}"
key="${FLOWY_SPARKLE_PRIVATE_ED_KEY:?private key required}"
unset FLOWY_SPARKLE_PRIVATE_ED_KEY
[[ -f "$feed" && ! -L "$feed" && "$feed" == *.xml ]] || exit 1
base="${FLOWY_RELEASE_BASE_URL:-https://github.com/AryaanSheth/flowy/releases/download/v$version}"
verify() {
  printf '%s' "$key" | "$tool" --verify --ed-key-file - "$@"
}
verify "$feed"
xmllint --nonet --noout "$feed"
signature="$(swift "$root/scripts/verify-appcast.swift" "$version" "$build" "$base" "$dmg" "$feed")"
verify "$dmg" "$signature"
