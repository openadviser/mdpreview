#!/usr/bin/env bash
#
# Embeds and validates the Developer ID provisioning profiles required by the
# group.* App Group entitlement on macOS 15+. Run after archive/build and before
# codesign so the profiles become part of the signed app and extension bundles.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

die() { echo "error: $*" >&2; exit 1; }

APP_PATH="${1:-${APP_PATH:-$REPO_ROOT/apple/build/mdpreview.xcarchive/Products/Applications/MD Preview.app}}"
APPEX_PATH="$APP_PATH/Contents/PlugIns/PreviewExtension.appex"

[ -d "$APP_PATH" ] || die "app bundle not found at '$APP_PATH'."
[ -d "$APPEX_PATH" ] || die "embedded extension not found at '$APPEX_PATH'."

: "${APP_PROVISIONING_PROFILE:?APP_PROVISIONING_PROFILE is required (path or base64)}"
: "${APPEX_PROVISIONING_PROFILE:?APPEX_PROVISIONING_PROFILE is required (path or base64)}"
: "${TEAM_ID:?TEAM_ID is required}"

APP_BUNDLE_ID="${APP_BUNDLE_ID:-com.openadviser.mdpreview}"
APPEX_BUNDLE_ID="${APPEX_BUNDLE_ID:-com.openadviser.mdpreview.PreviewExtension}"
APP_GROUP_ID="${APP_GROUP_ID:-group.com.openadviser.mdpreview}"

WORK_DIR="$(mktemp -d)"
cleanup() { rm -rf "$WORK_DIR"; }
trap cleanup EXIT

decode_base64() {
  local input="$1" output="$2"
  printf '%s' "$input" | base64 -D > "$output" 2>/dev/null && return 0
  printf '%s' "$input" | base64 --decode > "$output" 2>/dev/null && return 0
  return 1
}

materialize_profile() {
  local input="$1" output="$2" label="$3"
  if [ -f "$input" ]; then
    cp "$input" "$output"
  elif ! decode_base64 "$input" "$output"; then
    die "$label is neither a readable profile path nor valid base64."
  fi
  chmod 600 "$output"
}

validate_profile() {
  local profile="$1" bundle_id="$2" label="$3" plist="$4"
  local application_id groups expiration expiration_epoch

  security cms -D -i "$profile" > "$plist" 2>/dev/null \
    || die "$label is not a valid signed provisioning profile."

  application_id="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$plist" 2>/dev/null || true)"
  [ "$application_id" = "$TEAM_ID.$bundle_id" ] \
    || die "$label authorizes '$application_id', expected '$TEAM_ID.$bundle_id'."

  groups="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.security.application-groups' "$plist" 2>/dev/null || true)"
  grep -Fq "$APP_GROUP_ID" <<<"$groups" \
    || die "$label does not authorize App Group '$APP_GROUP_ID'."

  expiration="$(/usr/libexec/PlistBuddy -c 'Print :ExpirationDate' "$plist" 2>/dev/null || true)"
  [ -n "$expiration" ] || die "$label has no expiration date."
  expiration_epoch="$(date -j -f '%a %b %d %T %Z %Y' "$expiration" '+%s' 2>/dev/null || true)"
  [ -n "$expiration_epoch" ] || die "$label has an unreadable expiration date: '$expiration'."
  [ "$expiration_epoch" -gt "$(date '+%s')" ] || die "$label expired on $expiration."

  echo "    $label: $application_id; expires $expiration"
}

APP_PROFILE="$WORK_DIR/app.provisionprofile"
APPEX_PROFILE="$WORK_DIR/appex.provisionprofile"
APP_PLIST="$WORK_DIR/app.plist"
APPEX_PLIST="$WORK_DIR/appex.plist"

actual_app_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)"
actual_appex_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APPEX_PATH/Contents/Info.plist" 2>/dev/null || true)"
[ "$actual_app_id" = "$APP_BUNDLE_ID" ] \
  || die "app bundle identifier is '$actual_app_id', expected '$APP_BUNDLE_ID'."
[ "$actual_appex_id" = "$APPEX_BUNDLE_ID" ] \
  || die "extension bundle identifier is '$actual_appex_id', expected '$APPEX_BUNDLE_ID'."

materialize_profile "$APP_PROVISIONING_PROFILE" "$APP_PROFILE" "app profile"
materialize_profile "$APPEX_PROVISIONING_PROFILE" "$APPEX_PROFILE" "extension profile"

echo "==> Validating Developer ID provisioning profiles"
validate_profile "$APP_PROFILE" "$APP_BUNDLE_ID" "app profile" "$APP_PLIST"
validate_profile "$APPEX_PROFILE" "$APPEX_BUNDLE_ID" "extension profile" "$APPEX_PLIST"

echo "==> Embedding provisioning profiles"
cp "$APP_PROFILE" "$APP_PATH/Contents/embedded.provisionprofile"
cp "$APPEX_PROFILE" "$APPEX_PATH/Contents/embedded.provisionprofile"
chmod 644 \
  "$APP_PATH/Contents/embedded.provisionprofile" \
  "$APPEX_PATH/Contents/embedded.provisionprofile"

echo "==> Provisioning profiles embedded for App Group $APP_GROUP_ID"
