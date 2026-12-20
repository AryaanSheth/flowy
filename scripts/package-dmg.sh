#!/usr/bin/env zsh
set -euo pipefail

APP_NAME="Flowy"
VERSION="${1:?version required}"
LAYOUT="${2:-finder}"
[[ $# -le 2 && ( "$LAYOUT" == finder || "$LAYOUT" == --ci-headless ) ]] || exit 2

REPO_ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd)"
APP_BUNDLE="$REPO_ROOT/target/release/bundle/macos/$APP_NAME.app"
DMG_NAME="$APP_NAME-$VERSION.dmg"
DMG_OUT="$REPO_ROOT/target/release/$DMG_NAME"
zsh "$REPO_ROOT/scripts/verify-package.sh" "$VERSION" "$APP_BUNDLE"
WORK="$(mktemp -d "$REPO_ROOT/target/release/.package.XXXXXXXX")"
RW_DMG="$WORK/layout.dmg"
STAGING="$WORK/stage"
MOUNT_POINT=""
BACKGROUND_DIR="$STAGING/.background"
BACKGROUND="$BACKGROUND_DIR/background.png"
MODULE_CACHE="$REPO_ROOT/.build/module-cache"

hdiutil_retry() {
  local attempts=4
  local delay=2
  local output
  local status_code

  for attempt in $(seq 1 "$attempts"); do
    set +e
    output="$(hdiutil "$@" 2>&1)"
    status_code=$?
    set -e

    if [[ "$status_code" -eq 0 ]]; then
      printf '%s\n' "$output"
      return 0
    fi

    if [[ "$attempt" -eq "$attempts" || "$output" != *"Resource busy"* ]]; then
      printf '%s\n' "$output" >&2
      return "$status_code"
    fi

    printf 'hdiutil %s failed with Resource busy; retrying (%d/%d)...\n' "$1" "$attempt" "$attempts" >&2
    sleep "$delay"
  done
}

cleanup() {
  if [[ -n "${MOUNT_POINT:-}" ]]; then
    hdiutil_retry detach "$MOUNT_POINT" || exit 1
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "Staging: $STAGING"
mkdir -p "$BACKGROUND_DIR" "$MODULE_CACHE"
cp -R "$APP_BUNDLE" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"

CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
  xcrun swift "$REPO_ROOT/scripts/dmg-background.swift" "$BACKGROUND"

echo "Creating $DMG_NAME ($LAYOUT)..."
if [[ "$LAYOUT" == --ci-headless ]]; then
  hdiutil_retry create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDZO "$WORK/$DMG_NAME"
else
  hdiutil_retry create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDRW "$RW_DMG"
  MOUNT_POINT="$WORK/volume"
  hdiutil_retry attach "$RW_DMG" -readwrite -noverify -noautoopen -mountpoint "$MOUNT_POINT"
  osascript - "$MOUNT_POINT" <<EOF >/dev/null
on run argv
set volumePath to item 1 of argv
tell application "Finder"
  set dmgFolder to POSIX file volumePath as alias
  set backgroundFile to POSIX file (volumePath & "/.background/background.png") as alias
  open dmgFolder
  activate
  delay 0.5

  set dmgWindow to front window
  set current view of dmgWindow to icon view
  set toolbar visible of dmgWindow to false
  set statusbar visible of dmgWindow to false
  set bounds of dmgWindow to {100, 100, 760, 520}

  set viewOptions to icon view options of dmgWindow
  set arrangement of viewOptions to not arranged
  set icon size of viewOptions to 104
  set text size of viewOptions to 14
  set background picture of viewOptions to backgroundFile

  set position of item "$APP_NAME.app" of dmgWindow to {190, 230}
  set position of item "Applications" of dmgWindow to {490, 230}
  close dmgWindow
end tell
end run
EOF

  sync
  hdiutil_retry detach "$MOUNT_POINT"
  MOUNT_POINT=""
  hdiutil_retry convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$WORK/$DMG_NAME"
fi
zsh "$REPO_ROOT/scripts/verify-package.sh" "$VERSION" "$WORK/$DMG_NAME"
mv "$WORK/$DMG_NAME" "$DMG_OUT"
echo "Done: $DMG_OUT"

# Unversioned alias so releases/latest/download/Flowy.dmg always resolves
cp "$DMG_OUT" "$REPO_ROOT/target/release/Flowy.dmg"
echo "Alias: $REPO_ROOT/target/release/Flowy.dmg"
