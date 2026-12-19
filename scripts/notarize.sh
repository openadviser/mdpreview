#!/usr/bin/env bash
#
# notarize.sh — Notarize, staple, and verify a signed mdpreview artifact (.app or .dmg).
#
# Notarization step of docs/how-to/release-a-new-version.md. The canonical release order is:
#
#   1. scripts/codesign.sh        sign MD Preview.app inside-out (hardened runtime).
#   2. scripts/notarize.sh <app>  ZIP + notarize + staple + verify the .app  ← BEFORE the DMG.
#   3. scripts/make-dmg.sh        build the DMG from the now-stapled .app.
#   4. scripts/codesign.sh --dmg  sign the DMG with the same Developer ID identity.
#   5. scripts/notarize.sh <dmg>  notarize + staple + verify the DMG.
#
# Stapling the .app (step 2) is what makes the installed app carry its own notarization ticket:
# Homebrew copies the .app OUT of the DMG, so a ticket on the DMG alone would leave the first
# offline launch facing a Gatekeeper prompt. This script therefore detects the artifact type
# and runs the right flow; run it twice (app, then DMG) per the order above. The DMG must
# already carry a Developer ID signature: Gatekeeper assesses the DMG's own signature, which
# the signed app inside and the stapled ticket do not supply, so an unsigned DMG is refused
# before it is submitted.
#
# Usage:
#   scripts/notarize.sh ARTIFACT_PATH        # ARTIFACT_PATH is a .app bundle or a .dmg
#
# Required credentials (App Store Connect API key for notarytool) — one of:
#   ASC_KEYCHAIN_PROFILE   Name of a `notarytool store-credentials` profile (preferred locally).
# or the API-key trio:
#   ASC_KEY_ID             App Store Connect API Key ID.
#   ASC_ISSUER_ID          App Store Connect Issuer ID.
#   ASC_KEY                Path to (or PEM contents of) the AuthKey_*.p8 private key.
#
# These are SECRETS supplied by the user — never hardcoded. The script FAILS CLEARLY when they
# are absent, so unsigned local/PR builds skip notarization instead of erroring obscurely.

set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

# ── Arguments ────────────────────────────────────────────────────────────────
ARTIFACT_PATH="${1:-${ARTIFACT_PATH:-${DMG_PATH:-}}}"
[ -n "$ARTIFACT_PATH" ] || die "usage: scripts/notarize.sh ARTIFACT_PATH   (a .app or .dmg)"

# ── Resolve notarytool authentication (env only) ─────────────────────────────
NOTARY_AUTH=()
KEY_DIR=""
MOUNT_DIR=""
ZIP_DIR=""
SUBMIT_LOG=""

# Runs on every exit. Each step is an if-block (never a bare `[ ... ] && ...` whose false
# test would become the trap's status under `set -e`), and the script's own exit status
# is preserved so a successful run still exits 0 and a failure keeps its code.
cleanup() {
  local rc=$?
  if [ -n "$KEY_DIR" ] && [ -d "$KEY_DIR" ]; then
    rm -rf "$KEY_DIR"
  fi
  if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
    hdiutil detach "$MOUNT_DIR" >/dev/null 2>&1 || true
    rmdir "$MOUNT_DIR" 2>/dev/null || true
  fi
  if [ -n "$ZIP_DIR" ] && [ -d "$ZIP_DIR" ]; then
    rm -rf "$ZIP_DIR"
  fi
  if [ -n "$SUBMIT_LOG" ] && [ -f "$SUBMIT_LOG" ]; then
    rm -f "$SUBMIT_LOG"
  fi
  exit "$rc"
}
trap cleanup EXIT

if [ -n "${ASC_KEYCHAIN_PROFILE:-}" ]; then
  NOTARY_AUTH=(--keychain-profile "$ASC_KEYCHAIN_PROFILE")
elif [ -n "${ASC_KEY_ID:-}" ] || [ -n "${ASC_ISSUER_ID:-}" ] || [ -n "${ASC_KEY:-}" ]; then
  [ -n "${ASC_KEY_ID:-}" ]    || die "ASC_KEY_ID is missing (needed with the API-key trio)."
  [ -n "${ASC_ISSUER_ID:-}" ] || die "ASC_ISSUER_ID is missing (needed with the API-key trio)."
  [ -n "${ASC_KEY:-}" ]       || die "ASC_KEY is missing (needed with the API-key trio)."

  if [ -f "$ASC_KEY" ]; then
    KEYFILE="$ASC_KEY"
  else
    # Not a path → treat as the PEM contents of the .p8 (the usual CI secret form).
    # The key ID becomes part of a file name, so accept only the Key ID alphabet.
    case "$ASC_KEY_ID" in
      *[!A-Za-z0-9]*) die "ASC_KEY_ID must be alphanumeric (got '$ASC_KEY_ID')." ;;
    esac
    # Write the key into a private (0700) temp dir with a 077 umask so it is never
    # readable by other users, even briefly; the EXIT trap removes the whole dir.
    KEY_DIR="$(mktemp -d -t mdpreview_asckey)"
    KEYFILE="$KEY_DIR/AuthKey_${ASC_KEY_ID}.p8"
    (umask 077 && printf '%s\n' "$ASC_KEY" > "$KEYFILE")
  fi
  NOTARY_AUTH=(--key "$KEYFILE" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
else
  cat >&2 <<'EOF'
error: no App Store Connect credentials for notarytool.

  Set either:
    ASC_KEYCHAIN_PROFILE=<profile-name>     # from `xcrun notarytool store-credentials`
  or the API-key trio:
    ASC_KEY_ID=...  ASC_ISSUER_ID=...  ASC_KEY=/path/to/AuthKey_XXXX.p8 (or PEM contents)

  These are user-supplied secrets. Unsigned local/PR builds should skip notarization.
EOF
  exit 1
fi

# ── Submit + wait (shared by both flows) ─────────────────────────────────────
submit_artifact() {
  local artifact="$1" status submission_id
  echo "==> Submitting to notarytool (this can take a few minutes): $artifact"
  # Global so the EXIT trap removes it on every path.
  SUBMIT_LOG="$(mktemp)"
  set +e
  xcrun notarytool submit "$artifact" "${NOTARY_AUTH[@]}" --wait --timeout 30m 2>&1 | tee "$SUBMIT_LOG"
  status=${PIPESTATUS[0]}
  set -e

  if [ "$status" -ne 0 ]; then
    # Pull the submission id (if one was issued) out of the captured output and print the
    # detailed notary log. sed exits 0 on no match: a failure before submission (bad
    # credentials, network) has no id and must still reach the message below.
    submission_id="$(sed -nE '/id: [0-9a-fA-F-]{8,}/{s/.*id: ([0-9a-fA-F-]{8,}).*/\1/p;q;}' "$SUBMIT_LOG")"
    if [ -n "$submission_id" ]; then
      echo "==> Notarization did not succeed — fetching log for $submission_id"
      xcrun notarytool log "$submission_id" "${NOTARY_AUTH[@]}" || true
    else
      echo "==> notarytool did not return a submission id; the upload was not accepted."
    fi
    die "notarization failed (see log above)."
  fi
  rm -f "$SUBMIT_LOG"
  SUBMIT_LOG=""
}

# ── Flow: notarize + staple + verify the .app (BEFORE the DMG) ────────────────
notarize_app() {
  local app="$1" zip
  [ -d "$app" ] || die "app bundle not found at '$app' — build + sign it first (scripts/codesign.sh)."

  # notarytool needs a single-file upload; zip the bundle preserving its structure.
  ZIP_DIR="$(mktemp -d)"
  zip="$ZIP_DIR/$(basename "$app").zip"
  echo "==> Zipping app for notarization: $zip"
  /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"

  submit_artifact "$zip"

  echo "==> Stapling notarization ticket to the app"
  xcrun stapler staple "$app"

  echo "==> Verifying app (codesign --verify --strict, spctl, stapler validate)"
  codesign --verify --strict --verbose=2 "$app"
  spctl --assess --type exec --verbose=2 "$app"
  xcrun stapler validate "$app"

  echo "==> Done. Notarized + stapled app: $app"
}

# ── Flow: notarize + staple + verify the DMG ─────────────────────────────────
notarize_dmg() {
  local dmg="$1" app_in_dmg
  [ -f "$dmg" ] || die "DMG not found at '$dmg' — build it first (scripts/make-dmg.sh)."

  # Refuse an unsigned DMG before spending a notarization round trip on it: the
  # primary-signature assessment below would reject it after stapling.
  echo "==> Checking the DMG signature (codesign --verify --strict)"
  codesign --verify --strict --verbose=2 "$dmg" \
    || die "DMG is not validly signed — sign it first: scripts/codesign.sh --dmg \"$dmg\""

  submit_artifact "$dmg"

  echo "==> Stapling notarization ticket to the DMG"
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"

  echo "==> Verifying DMG with Gatekeeper (spctl)"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

  codesign --verify --strict --verbose=2 "$dmg"

  # Verify the stapled app inside the DMG (this is the copy Homebrew installs).
  echo "==> Mounting DMG to verify the app inside"
  MOUNT_DIR="$(mktemp -d)"
  hdiutil attach "$dmg" -nobrowse -readonly -mountpoint "$MOUNT_DIR" >/dev/null

  app_in_dmg="$(find "$MOUNT_DIR" -maxdepth 1 -name '*.app' -print | head -1)"
  [ -n "$app_in_dmg" ] || die "no .app found inside the DMG at '$MOUNT_DIR'."

  echo "==> Verifying app inside DMG: $(basename "$app_in_dmg")"
  codesign --verify --strict --verbose=2 "$app_in_dmg"
  spctl --assess --type exec --verbose=2 "$app_in_dmg"
  xcrun stapler validate "$app_in_dmg"

  hdiutil detach "$MOUNT_DIR" >/dev/null
  rmdir "$MOUNT_DIR" 2>/dev/null || true
  MOUNT_DIR=""

  echo "==> Done. Notarized + stapled DMG: $dmg"
}

# ── Dispatch on artifact type ────────────────────────────────────────────────
case "$ARTIFACT_PATH" in
  *.app|*.app/) notarize_app "${ARTIFACT_PATH%/}" ;;
  *.dmg)        notarize_dmg "$ARTIFACT_PATH" ;;
  *)            die "unsupported artifact '$ARTIFACT_PATH' (expected a .app bundle or a .dmg)." ;;
esac
