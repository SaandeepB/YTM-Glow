#!/usr/bin/env bash
# Builds what you publish: dist/Lumioke.dmg and dist/lumioke-extension.zip
# (the zip is for the Chrome Web Store). Doesn't upload anything.
#
#   VERSION=1.0.0 \
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE=ytm-glow \            # xcrun notarytool store-credentials ytm-glow
#   PRODUCT_ID=pdt_... CHECKOUT_URL=https://checkout.dodopayments.com/buy/pdt_... \
#   EXTENSION_URL=https://chromewebstore.google.com/detail/... \
#   scripts/release.sh
#
# DRY_RUN=1 allows missing settings, to try the packaging. Don't publish that.
# TEST_MODE=true uses Dodo's test environment.
set -euo pipefail
cd "$(dirname "$0")/.."

export PRICE="${PRICE:-₹799}"
if [[ -z "${DRY_RUN:-}" ]]; then
  for name in VERSION SIGN_IDENTITY NOTARY_PROFILE PRODUCT_ID CHECKOUT_URL EXTENSION_URL; do
    [[ -n "${!name:-}" ]] || { echo "error: $name is not set (see the top of scripts/release.sh)" >&2; exit 1; }
  done
fi

scripts/build-app.sh

rm -rf dist
mkdir -p dist/dmg
cp -R "build/Lumioke.app" dist/dmg/
ln -s /Applications dist/dmg/Applications
DMG=dist/Lumioke.dmg
hdiutil create -quiet -volname "Lumioke" -srcfolder dist/dmg -format UDZO "$DMG"
rm -rf dist/dmg

if [[ -n "${SIGN_IDENTITY:-}" ]]; then codesign --timestamp --sign "$SIGN_IDENTITY" "$DMG"; fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose "$DMG"
fi

(cd extension && zip -qr ../dist/lumioke-extension.zip . -x '.*')
ls -lh dist
