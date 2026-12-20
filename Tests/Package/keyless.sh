#!/usr/bin/env zsh
set -euo pipefail

version="${1:?version required}"
dmg="target/release/Flowy-$version.dmg"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cmp "$dmg" target/release/Flowy.dmg
zsh scripts/verify-package.sh "$version" "$dmg"

reject() {
  if zsh scripts/verify-package.sh "$@"; then
    echo "Unexpectedly accepted $*" >&2
    exit 1
  fi
}

stale=9.9.9
[[ "$version" != "$stale" ]] || stale=9.9.8
cp "$dmg" "$tmp/Flowy-$stale.dmg"
reject "$stale" "$tmp/Flowy-$stale.dmg"
head -c 4096 "$dmg" > "$tmp/Flowy-$version.dmg"
reject "$version" "$tmp/Flowy-$version.dmg"
app="$tmp/Flowy.app"
cp -R target/release/bundle/macos/Flowy.app "$app"
plutil -insert SUFeedURL-macos -string http://127.0.0.1/appcast.xml "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
if zsh scripts/verify-package.sh "$version" "$app" >"$tmp/override.log" 2>&1; then
  echo "Unexpectedly accepted updater override in keyless app" >&2
  exit 1
fi
grep -Fx "Invalid package: SUFeedURL-macos" "$tmp/override.log"
plutil -remove SUFeedURL-macos "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf x >> "$app/Contents/Resources/icon.icns"
reject "$version" "$app"
plutil -insert SUFeedURL -string http://127.0.0.1/appcast.xml "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
reject "$version" "$app"
