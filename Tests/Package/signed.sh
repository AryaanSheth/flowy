#!/usr/bin/env zsh
set -euo pipefail
set +x
umask 077

version="${1:?version required}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export FLOWY_SPARKLE_FRAMEWORK_PATH="${FLOWY_SPARKLE_FRAMEWORK_PATH:-$PWD/vendor/Sparkle/Sparkle.framework}"
export FLOWY_SPARKLE_SIGN_UPDATE="${FLOWY_SPARKLE_SIGN_UPDATE:-$PWD/vendor/Sparkle/bin/sign_update}"
unset FLOWY_SPARKLE_PUBLIC_ED_KEY FLOWY_SPARKLE_PRIVATE_ED_KEY FLOWY_CODESIGN_IDENTITY
cp -R Package.swift Package.resolved Sources Tests scripts icons "$tmp/"
cd "$tmp"
scripts/build-macos.sh --version "$version"
app=target/release/bundle/macos/Flowy.app
test -d "$app/Contents/Frameworks/Sparkle.framework"
if plutil -type SUPublicEDKey "$app/Contents/Info.plist"; then exit 1; fi

export FLOWY_RELEASE_BASE_URL=http://127.0.0.1:65535
export FLOWY_SPARKLE_FEED_URL="$FLOWY_RELEASE_BASE_URL/appcast.xml"
swift -e 'import CryptoKit; import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.publicKey.rawRepresentation.base64EncodedString())
try key.rawRepresentation.base64EncodedString().write(toFile: "private", atomically: true, encoding: .utf8)' > public
export FLOWY_SPARKLE_PUBLIC_ED_KEY="$(<public)"
scripts/build-macos.sh --version "$version"
scripts/package-dmg.sh "$version" --ci-headless
dmg="target/release/Flowy-$version.dmg"
export FLOWY_SPARKLE_PRIVATE_ED_KEY="$(<private)"
scripts/generate-appcast.sh "$version" "$dmg" appcast.xml
zsh Tests/Package/mounted-metadata.sh "$version" "$app" "$tmp/metadata"

reject() {
  if "$@"; then
    echo "Unexpectedly accepted $*" >&2
    exit 1
  fi
}

reject scripts/generate-appcast.sh "$version" "$dmg" appcast.xml
reject env -u FLOWY_SPARKLE_PRIVATE_ED_KEY scripts/generate-appcast.sh "$version" "$dmg" missing.xml
test ! -e missing.xml
verify() { zsh scripts/verify-appcast.sh "$version" "$1" "$2"; }
verify "$dmg" appcast.xml
for change in 's/length="[0-9]+"/length="1"/' 's/Flowy-([0-9.]+).dmg/Other.dmg/' \
  's/:version>[0-9]+</:version>0</' 's/:shortVersionString>[0-9.]+</:shortVersionString>0.0.0</' \
  's/13.0</14.0</' 's/application\/x-apple-diskimage/text\/plain/' \
  's/edSignature="[^"]+"/edSignature="bad"/' 's/<enclosure /<enclosure\/><enclosure /'; do
  sed -E "$change" appcast.xml > alternative.xml
  if cmp -s appcast.xml alternative.xml; then exit 1; fi
  "$FLOWY_SPARKLE_SIGN_UPDATE" --ed-key-file private alternative.xml
  "$FLOWY_SPARKLE_SIGN_UPDATE" --verify --ed-key-file private alternative.xml
  reject verify "$dmg" alternative.xml
done
sed 's/Flowy Updates/Changed Updates/' appcast.xml > alternative.xml
reject verify "$dmg" alternative.xml
cp "$dmg" "Flowy-$version.dmg"
printf X | dd of="Flowy-$version.dmg" bs=1 count=1 conv=notrunc
reject verify "Flowy-$version.dmg" appcast.xml
reject env FLOWY_SPARKLE_PUBLIC_ED_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= \
  zsh scripts/verify-appcast.sh "$version" "$dmg" appcast.xml
unset FLOWY_SPARKLE_PRIVATE_ED_KEY FLOWY_SPARKLE_PUBLIC_ED_KEY FLOWY_SPARKLE_FRAMEWORK_PATH
reject zsh scripts/verify-package.sh "$version" "$app"
scripts/build-macos.sh --version "$version"
test ! -e "$app/Contents/Frameworks/Sparkle.framework"
