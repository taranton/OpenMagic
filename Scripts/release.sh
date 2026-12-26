#!/bin/zsh
# Makes build/release/OpenMagic-VERSION.dmg that opens on any Mac: Apple silicon and Intel, signed, checked by Apple.
#   SIGN_ID="Developer ID Application: …" NOTARY_PROFILE=name Scripts/release.sh
# The profile is one saved with `xcrun notarytool store-credentials`. The app is sent to Apple, nowhere else.
set -euo pipefail
cd "${0:A:h}/.."
: "${SIGN_ID:?a Developer ID Application identity is needed}" "${NOTARY_PROFILE:?a notarytool profile is needed}"
export SIGN_ID VERSION="${VERSION:-0.1.4}" UNIVERSAL=1 OUT=build/release
Scripts/build.sh
APP="$OUT/OpenMagic.app"; DMG="$OUT/OpenMagic-$VERSION.dmg"; WORK="$(mktemp -d)"

check() {   # sends a file to Apple and stops unless it is accepted
  local answer; answer="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || true
  print -r -- "$answer" | grep -E "^ *(id|status):" | tail -2
  [[ "$answer" == *"status: Accepted"* ]] || { print -r -- "$answer"; exit 1; }
}

ditto -c -k --keepParent "$APP" "$WORK/app.zip"
check "$WORK/app.zip"
xcrun stapler staple -q "$APP"

mkdir "$WORK/disk"
ditto "$APP" "$WORK/disk/OpenMagic.app"
ln -s /Applications "$WORK/disk/Applications"
hdiutil create -quiet -volname OpenMagic -srcfolder "$WORK/disk" -format UDZO -ov "$DMG"
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
check "$DMG"
xcrun stapler staple -q "$DMG"

spctl -a -t exec -vv "$APP"
spctl -a -t open --context context:primary-signature -vv "$DMG"
ditto "$DMG" "$OUT/OpenMagic.dmg"   # the same file under a name that stays: the download links point at it
print "$DMG  $(du -h "$DMG" | cut -f1)"
