#!/usr/bin/env zsh
set -euo pipefail

version="${1:?version required}"
source_app="${2:?configured app required}"
work="${3:?fresh fixture directory required}"
mkdir "$work"
failures=0
for field in CFBundleShortVersionString SUPublicEDKey CFBundleVersion SUFeedURL SURequireSignedFeed \
  CFBundleShortVersionString-macos CFBundleVersion-macos SUPublicEDKey-macos SUFeedURL-macos \
  SURequireSignedFeed-macos feedPort enclosurePort Applications; do
  dir="$work/$field"
  mkdir -p "$dir/stage"
  cp -R "$source_app" "$dir/stage/Flowy.app"
  app="$dir/stage/Flowy.app"
  plist="$app/Contents/Info.plist"
  expected="Invalid package: $field"
  link=/Applications
  feed="${FLOWY_SPARKLE_FEED_URL:?}"
  base="${FLOWY_RELEASE_BASE_URL:?}"
  case "$field" in
    CFBundleShortVersionString) plutil -replace "$field" -string "$version"$'\n' "$plist" ;;
    SUPublicEDKey) plutil -replace "$field" -string "${FLOWY_SPARKLE_PUBLIC_ED_KEY:?}"$'\n' "$plist" ;;
    CFBundleVersion) plutil -replace "$field" -string "$(plutil -extract CFBundleVersion raw "$plist")"$'\n\n' "$plist" ;;
    SUFeedURL) plutil -replace "$field" -string "$feed"$'\n' "$plist" ;;
    SURequireSignedFeed) plutil -replace "$field" -string true "$plist" ;;
    CFBundleShortVersionString-macos) plutil -insert "$field" -string 9.9.9 "$plist" ;;
    CFBundleVersion-macos) plutil -insert "$field" -string 10202 "$plist" ;;
    SUPublicEDKey-macos) plutil -insert "$field" -string "${FLOWY_SPARKLE_PUBLIC_ED_KEY:?}"$'\n' "$plist" ;;
    SUFeedURL-macos) plutil -insert "$field" -string invalid "$plist" ;;
    SURequireSignedFeed-macos) plutil -insert "$field" -bool false "$plist" ;;
    feedPort)
      feed=http://127.0.0.1:65536/appcast.xml
      plutil -replace SUFeedURL -string "$feed" "$plist"
      expected="Invalid package: SUFeedURL"
      ;;
    enclosurePort)
      base=http://127.0.0.1:65536
      expected="Invalid appcast: enclosure URL"
      ;;
    Applications)
      link=$'/Applications\n'
      expected="Invalid package: Applications link"
      ;;
  esac
  ln -s "$link" "$dir/stage/Applications"
  codesign --force --sign - "$app"
  codesign --verify --deep --strict "$app"
  dmg="$dir/Flowy-$version.dmg"
  hdiutil create -srcfolder "$dir/stage" -fs HFS+ -format UDZO "$dmg"
  if FLOWY_SPARKLE_FEED_URL="$feed" FLOWY_RELEASE_BASE_URL="$base" \
    scripts/generate-appcast.sh "$version" "$dmg" "$dir/appcast.xml" >"$dir/result" 2>&1; then
    echo "FAIL: signed an appcast for malformed $field" >&2
    failures=$((failures + 1))
  elif [[ -e "$dir/appcast.xml" ]] || ! grep -Fxq "$expected" "$dir/result"; then
    echo "FAIL: expected mounted $field rejection before appcast output" >&2
    failures=$((failures + 1))
  else
    echo "PASS: rejected mounted $field"
  fi
  tail -4 "$dir/result"
done
test "$failures" -eq 0
