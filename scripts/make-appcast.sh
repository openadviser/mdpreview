#!/usr/bin/env bash
#
# make-appcast.sh — generate an EdDSA-signed Sparkle appcast for a notarized DMG.
#
# Usage:
#   scripts/make-appcast.sh <path-to-dmg>
#
# Required env:
#   SPARKLE_PRIVATE_KEY   Base64 Sparkle EdDSA (Ed25519) private key. (gated secret)
#   VERSION               Marketing/short version, e.g. 0.1.0 (release.yml sets this;
#                         otherwise derived from the DMG filename).
#
# Optional env:
#   APPCAST_OUTPUT        Output path (default: apple/build/appcast.xml).
#   APPCAST_DOWNLOAD_BASE Base URL the enclosure is built from (default: the GitHub
#                         release download URL for tag v$VERSION, from GITHUB_REPOSITORY).
#   APPCAST_CHANNEL_TITLE Appcast <title> (default: "mdpreview").
#   MIN_SYSTEM_VERSION    sparkle:minimumSystemVersion (default: 13.0).
#   SPARKLE_BIN           Directory containing Sparkle's `sign_update` tool, if not on PATH.
#   APPCAST_RELEASE_NOTES_URL  Optional <sparkle:releaseNotesLink> URL.
#
# This script NEVER hardcodes secrets; it fails clearly when SPARKLE_PRIVATE_KEY is
# absent. It is invoked by .github/workflows/release.yml only when the Sparkle gate
# is satisfied. See docs/how-to/release-a-new-version.md.

set -euo pipefail

die() { printf 'make-appcast: %s\n' "$*" >&2; exit 1; }

DMG_PATH="${1:-}"
[ -n "$DMG_PATH" ] || die "usage: make-appcast.sh <path-to-dmg>"
[ -f "$DMG_PATH" ] || die "DMG not found: $DMG_PATH"

: "${SPARKLE_PRIVATE_KEY:?SPARKLE_PRIVATE_KEY (base64 EdDSA private key) is required}"

DMG_NAME="$(basename "$DMG_PATH")"

# Derive VERSION from the DMG filename (mdpreview-<version>.dmg) if not provided.
VERSION="${VERSION:-}"
if [ -z "$VERSION" ]; then
  VERSION="${DMG_NAME#mdpreview-}"
  VERSION="${VERSION%.dmg}"
fi
[ -n "$VERSION" ] || die "could not determine VERSION (pass via env or name the DMG mdpreview-<version>.dmg)"

OUTPUT="${APPCAST_OUTPUT:-apple/build/appcast.xml}"
CHANNEL_TITLE="${APPCAST_CHANNEL_TITLE:-mdpreview}"
MIN_SYSTEM_VERSION="${MIN_SYSTEM_VERSION:-13.0}"

# Build the enclosure download URL (GitHub release asset for tag v$VERSION by default).
if [ -n "${APPCAST_DOWNLOAD_BASE:-}" ]; then
  DOWNLOAD_URL="${APPCAST_DOWNLOAD_BASE%/}/${DMG_NAME}"
else
  REPO="${GITHUB_REPOSITORY:-}"
  [ -n "$REPO" ] || die "set APPCAST_DOWNLOAD_BASE or GITHUB_REPOSITORY to build the enclosure URL"
  DOWNLOAD_URL="https://github.com/${REPO}/releases/download/v${VERSION}/${DMG_NAME}"
fi

# Locate Sparkle's sign_update tool (it produces the EdDSA signature + byte length).
find_sign_update() {
  if [ -n "${SPARKLE_BIN:-}" ] && [ -x "${SPARKLE_BIN%/}/sign_update" ]; then
    printf '%s' "${SPARKLE_BIN%/}/sign_update"; return 0
  fi
  if command -v sign_update >/dev/null 2>&1; then
    command -v sign_update; return 0
  fi
  # Common SwiftPM artifact / Homebrew locations.
  local c
  for c in \
    "$HOME/Library/Developer/Xcode/DerivedData"/*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update \
    "$(brew --prefix 2>/dev/null)/Caskroom/sparkle"/*/bin/sign_update \
    apple/build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update \
    bin/sparkle/sign_update; do
    [ -x "$c" ] && { printf '%s' "$c"; return 0; }
  done
  return 1
}

SIGN_UPDATE="$(find_sign_update || true)"
[ -n "$SIGN_UPDATE" ] || die "Sparkle 'sign_update' tool not found. Install Sparkle and set SPARKLE_BIN to its bin/ dir (the tool ships in Sparkle's release artifacts)."

# sign_update signs the DMG and prints e.g.:
#   sparkle:edSignature="…" length="12345"
#
# NEVER pass the EdDSA private key on the command line — argv is visible in `ps`.
# Materialize it to a 0600 temp file that is removed on exit (trap) and hand sign_update
# only that file's path (key-file mode: -f or --ed-key-file). A sign_update without key-file
# mode would need the key itself as an argument (-s), so such a tool is refused instead.
KEYFILE="$(mktemp -t mdpreview-sparkle-key)"
key_cleanup() { rm -f "$KEYFILE" 2>/dev/null || true; }
trap key_cleanup EXIT
chmod 600 "$KEYFILE"
printf '%s' "$SPARKLE_PRIVATE_KEY" > "$KEYFILE"

SIGN_UPDATE_HELP="$("$SIGN_UPDATE" --help 2>&1 || true)"
if grep -qE -- '(^|[[:space:]])-f([[:space:]]|<|,)' <<<"$SIGN_UPDATE_HELP"; then
  SIG_ATTRS="$("$SIGN_UPDATE" -f "$KEYFILE" "$DMG_PATH")"
elif grep -qE -- '--ed-key-file' <<<"$SIGN_UPDATE_HELP"; then
  SIG_ATTRS="$("$SIGN_UPDATE" --ed-key-file "$KEYFILE" "$DMG_PATH")"
else
  die "'$SIGN_UPDATE' does not support key-file mode (-f / --ed-key-file); refusing to pass the private key as an argument. Use a Sparkle release whose sign_update supports -f."
fi
[ -n "$SIG_ATTRS" ] || die "sign_update produced no signature output"
case "$SIG_ATTRS" in
  *sparkle:edSignature=*) : ;;
  *) die "unexpected sign_update output: $SIG_ATTRS" ;;
esac

PUB_DATE="$(date -R 2>/dev/null || date '+%a, %d %b %Y %H:%M:%S %z')"

RELEASE_NOTES_LINK=""
[ -n "${APPCAST_RELEASE_NOTES_URL:-}" ] && \
  RELEASE_NOTES_LINK="      <sparkle:releaseNotesLink>${APPCAST_RELEASE_NOTES_URL}</sparkle:releaseNotesLink>"

mkdir -p "$(dirname "$OUTPUT")"
cat > "$OUTPUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>${CHANNEL_TITLE}</title>
    <description>Updates for mdpreview.</description>
    <language>en</language>
    <item>
      <title>mdpreview ${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${VERSION}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${MIN_SYSTEM_VERSION}</sparkle:minimumSystemVersion>
${RELEASE_NOTES_LINK}
      <enclosure url="${DOWNLOAD_URL}" type="application/octet-stream" ${SIG_ATTRS} />
    </item>
  </channel>
</rss>
XML

# Drop the empty release-notes line if unused (keeps the XML clean).
if [ -z "${APPCAST_RELEASE_NOTES_URL:-}" ]; then
  grep -v '^$' "$OUTPUT" > "$OUTPUT.tmp" && mv "$OUTPUT.tmp" "$OUTPUT"
fi

printf 'make-appcast: wrote %s (version %s, enclosure %s)\n' "$OUTPUT" "$VERSION" "$DOWNLOAD_URL"
