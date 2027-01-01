#!/usr/bin/env bash
# Builds "Lumioke.app" (Apple silicon) into build/. Ad-hoc signed unless
# SIGN_IDENTITY is set. For a public, paid build use scripts/release.sh.
#
#   scripts/build-app.sh            # release build
#   CONFIG=debug scripts/build-app.sh
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
CONFIG="${CONFIG:-release}"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
APP="$ROOT/build/Lumioke.app"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "warning: building on $(uname -m); the app targets Apple silicon." >&2
fi

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG" --product YTMGlow
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/YTMGlow" "$APP/Contents/MacOS/YTMGlow"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Resources/Info.plist > "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" >/dev/null
fi
# Tells male and female voices apart on the karaoke screen.
cp -R Resources/SingerVoice.mlpackage Resources/SingerVoice-LICENSE.txt "$APP/Contents/Resources/"
# Ship the browser extension inside the app so the popover can install it.
cp -R extension "$APP/Contents/Resources/extension"
# Subscription settings (see scripts/release.sh). Without them Pro is on.
set_plist() { [[ -z "$3" ]] || plutil -insert "$1" "-$2" "$3" "$APP/Contents/Info.plist"; }
set_plist YTMGlowProductID string "${PRODUCT_ID:-}"
set_plist YTMGlowCheckoutURL string "${CHECKOUT_URL:-}"
set_plist YTMGlowPrice string "${PRICE:-}"
set_plist YTMGlowTestMode bool "${TEST_MODE:-}"
set_plist YTMGlowExtensionURL string "${EXTENSION_URL:-}"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  echo "==> Signing as $SIGN_IDENTITY"
  codesign --force --options runtime --timestamp --entitlements Resources/YTMGlow.entitlements --sign "$SIGN_IDENTITY" "$APP"
else
  echo "==> Ad-hoc signing"
  codesign --force --sign - --timestamp=none "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"

echo "==> Done: $APP"
