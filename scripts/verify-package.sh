#!/usr/bin/env zsh
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
source "$root/scripts/package-version.sh"
version="${1:?version required}"
artifact="${2:?app or DMG required}"
build="$(sparkle_build_version "$version")"

fail() { echo "Invalid package: $*" >&2; exit 1; }

[[ -e "$artifact" && ! -L "$artifact" ]] || fail "$artifact"
case "$artifact" in
  *.dmg)
    [[ "$(basename "$artifact")" == "Flowy-$version.dmg" ]] || fail "filename"
    hdiutil verify "$artifact"
    work="$(mktemp -d)"
    mount="$work/volume"
    cleanup() {
      if [[ -d "$mount" ]]; then
        hdiutil detach "$mount" || exit 1
      fi
      rmdir "$work"
    }
    trap cleanup EXIT
    hdiutil attach "$artifact" -readonly -nobrowse -noautoopen -mountpoint "$mount"
    [[ -L "$mount/Applications" ]] || fail "Applications link"
    readlink -n "$mount/Applications" | cmp -s - <(printf %s /Applications) || fail "Applications link"
    app="$mount/Flowy.app"
    ;;
  *.app) app="$artifact" ;;
  *) fail "expected .app or .dmg" ;;
esac

plist="$app/Contents/Info.plist"
exe="$app/Contents/MacOS/Flowy"
for entry in "$app" "$app/Contents" "$app/Contents/MacOS" "$exe" "$plist"; do
  [[ ! -L "$entry" && -e "$entry" ]] || fail "$entry"
done
[[ -x "$exe" && "$(lipo -archs "$exe")" == arm64 ]] || fail "arm64 executable"
codesign --verify --deep --strict "$app"
plutil -lint "$plist"
expect() {
  plutil -extract "$1" raw -expect "${3:-string}" -n -o - "$plist" |
    cmp -s - <(printf '%s' "$2") || fail "$1"
}
expect CFBundleIdentifier com.flowy.app
expect CFBundlePackageType APPL
expect CFBundleExecutable Flowy
expect CFBundleShortVersionString "$version"
expect CFBundleVersion "$build"
expect LSMinimumSystemVersion 13.0
framework="$app/Contents/Frameworks/Sparkle.framework"
key="${FLOWY_SPARKLE_PUBLIC_ED_KEY:-}"
links="$(otool -L "$exe" | awk '/Sparkle.framework/ {print $1}')"
if [[ -n "$key" || -d "${FLOWY_SPARKLE_FRAMEWORK_PATH:-$root/vendor/Sparkle/Sparkle.framework}" ]]; then
  [[ "$links" == @rpath/Sparkle.framework/Versions/B/Sparkle ]] || fail "Sparkle linkage"
  [[ -d "$framework" && ! -L "$framework" ]] || fail "embedded Sparkle"
  otool -l "$exe" | awk '$1=="path" && $2=="@executable_path/../Frameworks" {found=1} END {exit !found}' || fail "Sparkle rpath"
  for helper in Sparkle Autoupdate Updater.app XPCServices/{Installer,Downloader}.xpc; do
    codesign --verify --strict "$framework/Versions/B/$helper"
  done
else
  [[ -z "$links" && ! -e "$framework" && ! -L "$framework" ]] || fail "unexpected Sparkle"
fi
if [[ -n "$key" ]]; then
  feed="${FLOWY_SPARKLE_FEED_URL:-https://github.com/AryaanSheth/flowy/releases/latest/download/appcast.xml}"
  expect SUFeedURL "$feed"
  expect SUPublicEDKey "$key"
  expect SURequireSignedFeed true bool
  expect SUVerifyUpdateBeforeExtraction true bool
  expect SUEnableAutomaticChecks true bool
  expect SUAutomaticallyUpdate false bool
else
  for field in SUFeedURL SUPublicEDKey SUEnableAutomaticChecks SUAutomaticallyUpdate SURequireSignedFeed SUVerifyUpdateBeforeExtraction; do
    if plutil -type "$field" "$plist" >/dev/null 2>&1; then fail "unexpected $field"; fi
  done
fi
swift -D FLOWY_PACKAGE_CHECK "$root/Sources/Flowy/AutoUpdater.swift" bundle "$app"
echo "Verified $app $version ($build)"
