#!/usr/bin/env bash
#
# embed-bundle.sh — rsync the prebuilt web bundle (shared/dist/web) into the
# Quick Look appex's Resources/web.
#
# Invoked as an appex post-build script phase (see apple/project.yml) using Xcode's
# TARGET_BUILD_DIR / UNLOCALIZED_RESOURCES_FOLDER_PATH env vars, and also runnable
# standalone for debugging:
#
#     scripts/embed-bundle.sh [SRC_WEB_DIR] [DEST_WEB_DIR]
#
# Source-map files are excluded so the shipped appex stays slim.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# ── Source: the built web bundle ────────────────────────────────────────────
SRC_DIR="${1:-$REPO_ROOT/shared/dist/web}"

# ── Destination: the appex's Resources/web (Xcode) or an explicit arg ────────
if [[ -n "${2:-}" ]]; then
  DEST_DIR="$2"
elif [[ -n "${TARGET_BUILD_DIR:-}" && -n "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]]; then
  DEST_DIR="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/web"
else
  echo "error: no destination — set TARGET_BUILD_DIR + UNLOCALIZED_RESOURCES_FOLDER_PATH, or pass DEST_WEB_DIR." >&2
  exit 1
fi

if [[ ! -d "$SRC_DIR" ]]; then
  echo "error: web bundle not found at '$SRC_DIR' — build shared/ first (npm run build)." >&2
  exit 1
fi
if [[ ! -f "$SRC_DIR/preview.html" ]]; then
  echo "error: '$SRC_DIR' has no preview.html — is the bundle built?" >&2
  exit 1
fi

mkdir -p "$DEST_DIR"

rsync -a --delete \
  --exclude '*.map' \
  --exclude '.DS_Store' \
  "$SRC_DIR/" "$DEST_DIR/"

echo "embed-bundle: $SRC_DIR -> $DEST_DIR (source maps excluded)"
