#!/usr/bin/env bash
#
# make-dmg.sh — Build a distributable mdpreview .dmg with a drag-to-Applications affordance.
#
# Wraps an ALREADY SIGNED + NOTARIZED + STAPLED MD Preview.app into a compressed disk image that,
# when opened, shows the app next to an /Applications shortcut so the user can drag to install
# (docs/how-to/release-a-new-version.md). The canonical release order is:
#   codesign.sh (sign inside-out) → notarize.sh <app> (zip+notarize+staple the .app)
#   → make-dmg.sh (this) → codesign.sh --dmg <dmg> (sign the DMG)
#   → notarize.sh <dmg> (notarize+staple the DMG).
# Building from the already-stapled .app is what guarantees the copy Homebrew installs carries
# its own notarization ticket.
#
# Prefers `create-dmg` (Homebrew: `brew install create-dmg`) for a polished layout, and falls
# back to a plain `hdiutil` image (app + Applications symlink) when create-dmg is absent.
#
# The DMG produced here is UNSIGNED, so local/dev images need no signing identity. A release
# DMG must then be signed (scripts/codesign.sh --dmg, same Developer ID identity as the app)
# BEFORE scripts/notarize.sh notarizes + staples it: Gatekeeper assesses the DMG's own
# signature, and notarize.sh refuses an unsigned DMG.
#
# Usage:
#   scripts/make-dmg.sh [APP_PATH] [DMG_PATH]
#
#   APP_PATH   Path to the signed + stapled MD Preview.app (default: xcodebuild Release product).
#   DMG_PATH   Output .dmg path (default: apple/build/mdpreview-<version>.dmg).
#
# Optional env:
#   VOLUME_NAME  Mounted volume / window title (default: "mdpreview <version>").
#
# Fails clearly if the app bundle is missing. Never hardcodes secrets.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

die() { echo "error: $*" >&2; exit 1; }

# ── Arguments ────────────────────────────────────────────────────────────────
APP_PATH="${1:-${APP_PATH:-$REPO_ROOT/apple/build/Build/Products/Release/MD Preview.app}}"
DMG_PATH="${2:-${DMG_PATH:-}}"

[ -d "$APP_PATH" ] || die "app bundle not found at '$APP_PATH' — build, sign, and notarize/staple it first (scripts/codesign.sh + scripts/notarize.sh)."

APP_NAME="$(basename "$APP_PATH")"

# Derive the version from the app's Info.plist so the DMG file name + volume label track it.
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
  "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)"
[ -n "$VERSION" ] || VERSION="0.0.0"

if [ -z "$DMG_PATH" ]; then
  DMG_PATH="$REPO_ROOT/apple/build/mdpreview-$VERSION.dmg"
fi
VOLUME_NAME="${VOLUME_NAME:-mdpreview $VERSION}"

mkdir -p "$(dirname "$DMG_PATH")"
rm -f "$DMG_PATH"

# Stage a clean folder containing ONLY the app (so the image holds nothing stray).
STAGING="$(mktemp -d)"
cleanup() {
  local rc=$?
  if [ -n "${STAGING:-}" ]; then
    rm -rf "$STAGING"
  fi
  exit "$rc"
}
trap cleanup EXIT

echo "==> Staging $APP_NAME ($VERSION)"
cp -R "$APP_PATH" "$STAGING/"

# ── Build the image ──────────────────────────────────────────────────────────
if command -v create-dmg >/dev/null 2>&1; then
  echo "==> Building DMG with create-dmg"
  # --app-drop-link adds the drag-to-/Applications shortcut at the given position.
  # create-dmg can exit non-zero on headless runners (AppleScript window styling); the
  # image is still produced, so we verify the file afterwards rather than trusting status.
  create-dmg \
    --volname "$VOLUME_NAME" \
    --window-pos 200 120 \
    --window-size 660 420 \
    --icon-size 120 \
    --icon "$APP_NAME" 165 200 \
    --hide-extension "$APP_NAME" \
    --app-drop-link 495 200 \
    --no-internet-enable \
    "$DMG_PATH" "$STAGING" || echo "    note: create-dmg returned non-zero (often cosmetic on headless runners); verifying output..."
  [ -f "$DMG_PATH" ] || die "create-dmg did not produce '$DMG_PATH'."
else
  echo "==> create-dmg not found — using hdiutil fallback (app + Applications symlink)"
  # The /Applications symlink is the drag-to-install affordance in the fallback layout.
  ln -s /Applications "$STAGING/Applications"
  hdiutil create \
    -volname "$VOLUME_NAME" \
    -srcfolder "$STAGING" \
    -fs HFS+ \
    -format UDZO \
    -ov \
    "$DMG_PATH"
fi

# Verify the produced image is a complete, non-corrupt DMG — not merely that the
# file exists. `hdiutil verify` checks the image checksum/structure and exits non-zero on a
# truncated or corrupt image. Covers BOTH the create-dmg and the hdiutil fallback paths.
echo "==> Verifying DMG integrity (hdiutil verify)"
hdiutil verify "$DMG_PATH" || die "DMG failed integrity verification (corrupt or partial image): $DMG_PATH"

echo "==> Built (unsigned): $DMG_PATH"
echo "    Next (release): scripts/codesign.sh --dmg \"$DMG_PATH\"   (sign the DMG)"
echo "                    scripts/notarize.sh \"$DMG_PATH\"         (notarize + staple the DMG)"
