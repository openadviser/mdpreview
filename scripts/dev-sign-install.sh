#!/bin/bash
# Local-dev build + ad-hoc sign + install for manual testing WITHOUT a paid
# Apple Developer account. Ad-hoc signatures carry the entitlements plist
# (Quick Look refuses to register an appex without the sandbox entitlement),
# but are NOT distributable and app-group access may prompt on macOS 15+.
# Release builds use scripts/codesign.sh with a Developer ID instead.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-Debug}"
DERIVED="$(mktemp -d -t mdpreview-devbuild)"
APP="$DERIVED/Build/Products/$CONFIG/MD Preview.app"
APPEX="$APP/Contents/PlugIns/PreviewExtension.appex"
INSTALLED_APP="/Applications/MD Preview.app"
LEGACY_INSTALLED_APP="/Applications/mdpreview.app"
INSTALLED_APPEX="$INSTALLED_APP/Contents/PlugIns/PreviewExtension.appex"

cleanup() {
  rm -rf "$DERIVED"
}
trap cleanup EXIT

if [[ "$CONFIG" == "Debug" && "${MDPREVIEW_FULL_APPEX_ENTITLEMENTS:-0}" != "1" ]]; then
  APPEX_ENTITLEMENTS="$ROOT/apple/PreviewExtension/PreviewExtension-local.entitlements"
  APPEX_ENTITLEMENTS_LABEL="local smoke-test entitlements (no App Group / broad-read)"
elif [[ "$CONFIG" == "Debug" ]]; then
  APPEX_ENTITLEMENTS="$ROOT/apple/PreviewExtension/PreviewExtension-debug.entitlements"
  APPEX_ENTITLEMENTS_LABEL="full debug entitlements"
else
  APPEX_ENTITLEMENTS="$ROOT/apple/PreviewExtension/PreviewExtension-release.entitlements"
  APPEX_ENTITLEMENTS_LABEL="release entitlements"
fi
APP_ENTITLEMENTS="$ROOT/apple/App/mdpreview.entitlements"

echo "==> Removing stale local Quick Look copies"
if [ -d "$INSTALLED_APPEX" ]; then
  pluginkit -r "$INSTALLED_APPEX" >/dev/null 2>&1 || true
fi
if [ -d "$ROOT/apple/build" ]; then
  find "$ROOT/apple/build" -name PreviewExtension.appex -type d -prune -print | while read -r stale; do
    pluginkit -r "$stale" >/dev/null 2>&1 || true
    rm -rf "$stale"
  done
  find "$ROOT/apple/build" -name 'MD Preview.app' -type d -prune -print | while read -r stale; do
    rm -rf "$stale"
  done
fi
if [ -d "$HOME/Library/Developer/Xcode/DerivedData" ]; then
  find "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 1 -name 'mdpreview-*' -type d -print | while read -r stale; do
    find "$stale" -name PreviewExtension.appex -type d -prune -print | while read -r stale_appex; do
      pluginkit -r "$stale_appex" >/dev/null 2>&1 || true
    done
    rm -rf "$stale"
  done
fi

echo "==> Building web bundle"
(cd "$ROOT/shared" && npm run build --silent)

echo "==> Building app ($CONFIG, signing deferred)"
# ENABLE_DEBUG_DYLIB=NO: Debug builds otherwise split into stub + .debug.dylib,
# which dyld rejects under ad-hoc re-signing (library validation / unsigned nested code).
(cd "$ROOT/apple" && xcodegen generate --quiet && xcodebuild \
  -project mdpreview.xcodeproj -scheme mdpreview -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED" build CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO -quiet)

echo "==> Ad-hoc signing (inside-out, $APPEX_ENTITLEMENTS_LABEL; NO hardened runtime for local dev)"
# Sign any nested dylibs first (inside-out), then the appex, then the app.
find "$APP" -maxdepth 6 \( -name "*.dylib" -o -name "*.framework" \) -print 2>/dev/null | while read -r nested; do
  codesign --force --sign - "$nested"
done
codesign --force --sign - --entitlements "$APPEX_ENTITLEMENTS" "$APPEX"
codesign --force --sign - --entitlements "$APP_ENTITLEMENTS" "$APP"

echo "==> Verifying"
codesign --verify --deep --strict "$APP"
APPEX_SIGNED_ENTITLEMENTS="$(codesign -d --entitlements - "$APPEX" 2>&1 || true)"
grep -q "com.apple.security.app-sandbox" <<<"$APPEX_SIGNED_ENTITLEMENTS" \
  || { echo "ERROR: appex entitlements missing after signing"; exit 1; }

echo "==> Installing to /Applications (replacing any existing copy)"
rm -rf "$INSTALLED_APP"
rm -rf "$LEGACY_INSTALLED_APP"
cp -R "$APP" /Applications/

echo "==> Registering with LaunchServices + PluginKit"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALLED_APP"
pluginkit -a "$INSTALLED_APPEX" || true

echo "==> Resetting Quick Look caches"
"$ROOT/scripts/dev-reset-quicklook.sh"

open "$INSTALLED_APP"

echo "==> Done. Check registration with: pluginkit -m | grep -i mdpreview"
echo "    If not enabled: System Settings > General > Login Items & Extensions > Quick Look (macOS 15+)"
echo "                    System Settings > Privacy & Security > Extensions > Quick Look (macOS 13-14)"
