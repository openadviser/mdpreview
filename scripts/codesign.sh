#!/usr/bin/env bash
#
# codesign.sh — Hardened-runtime, Developer-ID, INSIDE-OUT code signing for mdpreview.
#
# Signs MD Preview.app for Developer-ID distribution (Homebrew cask / notarized DMG —
# NOT the Mac App Store). Order is load-bearing (docs/how-to/release-a-new-version.md):
# nested code (frameworks / helpers / XPC services) → PreviewExtension.appex →
# MD Preview.app. A container can only be signed after everything it embeds is signed; a
# mis-signed appex silently fails to register.
#
# Every binary is signed with the HARDENED RUNTIME (--options runtime), which notarization
# requires. The app and the appex are signed with their own entitlements; the appex uses a
# separate debug/release entitlement file (release omits get-task-allow, which notarization
# rejects when true). Nested frameworks/helpers are signed with
# the runtime but WITHOUT app entitlements.
#
# For --config release the repo entitlements are copied to a temp file and extended with
# com.apple.application-identifier ("$TEAM_ID.<CFBundleIdentifier>") and
# com.apple.developer.team-identifier, so each embedded Developer ID provisioning profile
# can authorize the restricted App Group. After signing, the signed entitlements and the
# leaf signing certificate are checked against each bundle's embedded.provisionprofile.
#
# With --dmg the script signs a finished disk image instead (Developer ID, secure timestamp,
# no hardened runtime or entitlements) and verifies it. The release runs this after
# scripts/make-dmg.sh and before scripts/notarize.sh <dmg>, using the same identity variables.
#
# Usage:
#   scripts/codesign.sh [--config debug|release] [APP_PATH]
#   scripts/codesign.sh --dmg DMG_PATH
#
#   --config   Which appex entitlements to use (default: release).
#   APP_PATH   Path to MD Preview.app (default: the matching xcodebuild Release/Debug product).
#   --dmg      Sign DMG_PATH (a disk image from scripts/make-dmg.sh) and exit.
#
# Required (one of):
#   SIGNING_IDENTITY   Developer-ID Application identity already in a keychain — the exact
#                      string or SHA-1 hash passed to `codesign --sign`
#                      (e.g. "Developer ID Application: Your Name (TEAMID)").
#   DEVELOPER_ID_CERT  Path to (or base64 of) a Developer-ID Application .p12 to import into a
#                      throwaway keychain (the CI flow). Requires DEVELOPER_ID_CERT_PASSWORD.
#                      If SIGNING_IDENTITY is unset it is auto-detected after import.
#
# Required for --config release:
#   TEAM_ID            Apple Developer Team ID (10 characters) that owns the bundle IDs,
#                      App Group, and provisioning profiles. With --dmg it is optional; when
#                      set, the DMG signature's team identifier must match it.
#
# Optional:
#   DEVELOPER_ID_CERT_PASSWORD  Password for the .p12 (required when DEVELOPER_ID_CERT is set).
#   KEYCHAIN_PASSWORD           Password for the throwaway keychain (default: random).
#
# This script NEVER hardcodes secrets and FAILS CLEARLY when no signing identity is available,
# so unsigned local/PR builds simply skip signing instead of producing a broken bundle.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

die() { echo "error: $*" >&2; exit 1; }

usage() {
  # Print the leading comment block (everything up to the first non-comment line).
  awk 'NR == 1 { next } !/^#/ { exit } { print }' "$0" | sed 's/^# \{0,1\}//'
}

# ── Parse arguments ──────────────────────────────────────────────────────────
CONFIG="release"
APP_PATH="${APP_PATH:-}"
DMG_PATH=""

while [ $# -gt 0 ]; do
  case "$1" in
    --config)   CONFIG="${2:-}"; shift 2 ;;
    --config=*) CONFIG="${1#*=}"; shift ;;
    --dmg)      DMG_PATH="${2:-}"; [ -n "$DMG_PATH" ] || die "--dmg needs a DMG path"; shift 2 ;;
    --dmg=*)    DMG_PATH="${1#*=}"; [ -n "$DMG_PATH" ] || die "--dmg needs a DMG path"; shift ;;
    -h|--help)  usage; exit 0 ;;
    --)         shift; break ;;
    -*)         die "unknown option '$1' (try --help)" ;;
    *)          APP_PATH="$1"; shift ;;
  esac
done

case "$CONFIG" in
  debug|release) ;;
  *) die "--config must be 'debug' or 'release' (got '$CONFIG')" ;;
esac

# ── Signing identity (env only; never hardcoded) ─────────────────────────────
SIGNING_IDENTITY="${SIGNING_IDENTITY:-${DEVELOPER_ID_APPLICATION:-}}"

# Throwaway temp material (p12 import and release entitlements); cleaned up on exit.
KEYCHAIN_TMP=""        # path to the throwaway keychain (under its own `mktemp -d` dir)
P12_TMP=""             # decoded .p12 (Developer-ID private material — must never persist)
WORK_TMP=""            # generated release entitlements + decoded profiles (`mktemp -d`)
# Preserves the script's exit status so cleanup never turns success into failure.
cleanup() {
  local rc=$?
  if [ -n "$P12_TMP" ] && [ -f "$P12_TMP" ]; then
    rm -f "$P12_TMP"
  fi
  if [ -n "$KEYCHAIN_TMP" ]; then
    security delete-keychain "$KEYCHAIN_TMP" >/dev/null 2>&1 || true
    rm -rf "$(dirname "$KEYCHAIN_TMP")" 2>/dev/null || true
  fi
  if [ -n "$WORK_TMP" ] && [ -d "$WORK_TMP" ]; then
    rm -rf "$WORK_TMP"
  fi
  exit "$rc"
}
trap cleanup EXIT

# Decode base64 portably: macOS uses `base64 -D`, GNU coreutils uses `base64 --decode`.
decode_base64() {
  local src="$1" dst="$2"
  printf '%s' "$src" | base64 -D       > "$dst" 2>/dev/null && return 0
  printf '%s' "$src" | base64 --decode > "$dst" 2>/dev/null && return 0
  return 1
}

import_p12_into_temp_keychain() {
  local p12_src="$1" p12_pw="$2" p12_file kcpw kc
  local existing=()

  if [ -f "$p12_src" ]; then
    p12_file="$p12_src"
  else
    # Not a file → assume a base64 blob (the usual CI secret form). Decode into a
    # locked-down temp file (chmod 600) that the EXIT trap removes — Developer-ID
    # private material must never be left on disk.
    P12_TMP="$(mktemp -t mdpreview_devid)"
    chmod 600 "$P12_TMP"
    if ! decode_base64 "$p12_src" "$P12_TMP"; then
      die "DEVELOPER_ID_CERT is neither a readable file nor valid base64."
    fi
    p12_file="$P12_TMP"
  fi

  kcpw="${KEYCHAIN_PASSWORD:-$(uuidgen)}"
  KEYCHAIN_TMP="$(mktemp -d)/mdpreview-signing.keychain-db"

  security create-keychain -p "$kcpw" "$KEYCHAIN_TMP"
  security set-keychain-settings -lut 21600 "$KEYCHAIN_TMP"   # auto-lock after 6h
  security unlock-keychain -p "$kcpw" "$KEYCHAIN_TMP"
  security import "$p12_file" -f pkcs12 -k "$KEYCHAIN_TMP" -P "$p12_pw" \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null
  # Allow codesign to use the imported key non-interactively.
  security set-key-partition-list -S apple-tool:,apple: -s -k "$kcpw" "$KEYCHAIN_TMP" >/dev/null

  # Prepend the temp keychain to the user search list so codesign can find the identity.
  while IFS= read -r kc; do
    kc="${kc//\"/}"
    kc="$(printf '%s' "$kc" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [ -n "$kc" ] && existing+=("$kc")
  done < <(security list-keychains -d user)
  # Guard the array expansion so it is safe under `set -u` on bash 3.2 (empty array).
  security list-keychains -d user -s "$KEYCHAIN_TMP" "${existing[@]+"${existing[@]}"}"
}

# Import the CI .p12 when given and settle SIGNING_IDENTITY; fail clearly when there is none.
resolve_signing_identity() {
  if [ -n "${DEVELOPER_ID_CERT:-}" ]; then
    [ -n "${DEVELOPER_ID_CERT_PASSWORD:-}" ] || die "DEVELOPER_ID_CERT is set but DEVELOPER_ID_CERT_PASSWORD is missing."
    echo "==> Importing Developer-ID certificate into a throwaway keychain"
    import_p12_into_temp_keychain "$DEVELOPER_ID_CERT" "$DEVELOPER_ID_CERT_PASSWORD"
    if [ -z "$SIGNING_IDENTITY" ]; then
      SIGNING_IDENTITY="$(security find-identity -v -p codesigning "$KEYCHAIN_TMP" \
        | awk -F'"' '/Developer ID Application/{print $2; exit}')"
    fi
  fi

  if [ -z "$SIGNING_IDENTITY" ]; then
    cat >&2 <<'EOF'
error: no Developer-ID signing identity available.

  Set one of:
    SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)"   # already in a keychain
  or, for CI:
    DEVELOPER_ID_CERT=/path/to/devid.p12 (or base64)  +  DEVELOPER_ID_CERT_PASSWORD=...

  Only an "Apple Development" cert is present locally; that cannot ship a notarized build.
  Unsigned local/PR builds should skip this step entirely.
EOF
    exit 1
  fi
}

# ── DMG mode: sign the finished disk image and stop ──────────────────────────
# A DMG is signed with the Developer ID identity and a secure timestamp only: no hardened
# runtime and no entitlements (those apply to code, not containers). Signing it before
# notarization is what lets Gatekeeper accept the stapled DMG's primary signature.
if [ -n "$DMG_PATH" ]; then
  [ -f "$DMG_PATH" ] || die "DMG not found at '$DMG_PATH' — build it first (scripts/make-dmg.sh)."
  resolve_signing_identity
  echo "==> Signing identity: $SIGNING_IDENTITY"
  echo "==> Signing DMG:      $DMG_PATH"
  codesign --force --timestamp --sign "$SIGNING_IDENTITY" "$DMG_PATH"
  echo "==> Verifying DMG signature (codesign --verify --strict)"
  codesign --verify --strict --verbose=2 "$DMG_PATH"
  if [ -n "${TEAM_ID:-}" ]; then
    dmg_team="$(codesign -dv "$DMG_PATH" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)"
    [ "$dmg_team" = "$TEAM_ID" ] \
      || die "DMG signature team identifier '$dmg_team' does not match TEAM_ID '$TEAM_ID'."
  fi
  echo "==> Done. Signed DMG: $DMG_PATH"
  exit 0
fi

# ── Resolve paths ────────────────────────────────────────────────────────────
if [ -z "$APP_PATH" ]; then
  case "$CONFIG" in
    release) APP_PATH="$REPO_ROOT/apple/build/Build/Products/Release/MD Preview.app" ;;
    debug)   APP_PATH="$REPO_ROOT/apple/build/Build/Products/Debug/MD Preview.app" ;;
  esac
fi

[ -d "$APP_PATH" ] || die "app bundle not found at '$APP_PATH' — build it first (xcodebuild ... build)."

APPEX_PATH="$APP_PATH/Contents/PlugIns/PreviewExtension.appex"
[ -d "$APPEX_PATH" ] || die "embedded appex not found at '$APPEX_PATH' — the app must embed PreviewExtension.appex."

APP_ENTITLEMENTS="$REPO_ROOT/apple/App/mdpreview.entitlements"
case "$CONFIG" in
  release) APPEX_ENTITLEMENTS="$REPO_ROOT/apple/PreviewExtension/PreviewExtension-release.entitlements" ;;
  debug)   APPEX_ENTITLEMENTS="$REPO_ROOT/apple/PreviewExtension/PreviewExtension-debug.entitlements" ;;
esac

[ -f "$APP_ENTITLEMENTS" ]   || die "missing app entitlements: $APP_ENTITLEMENTS"
[ -f "$APPEX_ENTITLEMENTS" ] || die "missing appex entitlements: $APPEX_ENTITLEMENTS"

# group.* App Groups are restricted entitlements on current macOS releases.
# Release bundles must carry a matching Developer ID provisioning profile for
# every entitled process; embed-provisioning-profiles.sh owns validation/copying.
if [ "$CONFIG" = "release" ]; then
  [ -f "$APP_PATH/Contents/embedded.provisionprofile" ] \
    || die "release app is missing Contents/embedded.provisionprofile — run scripts/embed-provisioning-profiles.sh first."
  [ -f "$APPEX_PATH/Contents/embedded.provisionprofile" ] \
    || die "release extension is missing Contents/embedded.provisionprofile — run scripts/embed-provisioning-profiles.sh first."

  # The profiles only authorize the App Group when the signature also carries the
  # application-identifier / team-identifier entitlements, which need the Team ID.
  TEAM_ID="${TEAM_ID:-}"
  [ -n "$TEAM_ID" ] || die "TEAM_ID is required for --config release (Apple Developer Team ID that owns the provisioning profiles)."
  case "$TEAM_ID" in
    *[!A-Z0-9]*) die "TEAM_ID must be the 10-character Apple Developer Team ID (got '$TEAM_ID')." ;;
  esac
  [ "${#TEAM_ID}" -eq 10 ] || die "TEAM_ID must be the 10-character Apple Developer Team ID (got '$TEAM_ID')."
fi

PLISTBUDDY=/usr/libexec/PlistBuddy

bundle_identifier() {
  "$PLISTBUDDY" -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true
}

# Release: copy a target's repo entitlements and add the identifiers the Developer ID
# provisioning profile is keyed on. Without them the profile cannot authorize the
# restricted group.* App Group and the signed process is denied the container.
generate_release_entitlements() {
  local src="$1" bundle="$2" out="$3" bundle_id
  bundle_id="$(bundle_identifier "$bundle")"
  [ -n "$bundle_id" ] || die "cannot read CFBundleIdentifier from '$bundle/Contents/Info.plist'."
  cp "$src" "$out"
  "$PLISTBUDDY" -c 'Delete :com.apple.application-identifier' "$out" >/dev/null 2>&1 || true
  "$PLISTBUDDY" -c 'Delete :com.apple.developer.team-identifier' "$out" >/dev/null 2>&1 || true
  "$PLISTBUDDY" -c "Add :com.apple.application-identifier string $TEAM_ID.$bundle_id" "$out"
  "$PLISTBUDDY" -c "Add :com.apple.developer.team-identifier string $TEAM_ID" "$out"
}

if [ "$CONFIG" = "release" ]; then
  WORK_TMP="$(mktemp -d -t mdpreview_codesign)"
  echo "==> Generating release entitlements (Team ID $TEAM_ID)"
  generate_release_entitlements "$APPEX_ENTITLEMENTS" "$APPEX_PATH" "$WORK_TMP/PreviewExtension.entitlements"
  generate_release_entitlements "$APP_ENTITLEMENTS" "$APP_PATH" "$WORK_TMP/mdpreview.entitlements"
  APPEX_ENTITLEMENTS="$WORK_TMP/PreviewExtension.entitlements"
  APP_ENTITLEMENTS="$WORK_TMP/mdpreview.entitlements"
fi

resolve_signing_identity

echo "==> Signing identity: $SIGNING_IDENTITY"
echo "==> Target app:       $APP_PATH"
echo "==> Config:           $CONFIG"

# ── Signing helpers ──────────────────────────────────────────────────────────
# Nested code: hardened runtime + secure timestamp, NO app entitlements.
sign_runtime() {
  local target="$1"
  echo "    sign (runtime)      ${target#"$APP_PATH"/}"
  codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$target"
}

# A signable bundle (appex / app): hardened runtime + timestamp + its entitlements.
sign_bundle() {
  local target="$1" ent="$2"
  echo "    sign (entitlements) ${target#"$APP_PATH"/}  [$(basename "$ent")]"
  codesign --force --options runtime --timestamp \
    --entitlements "$ent" --sign "$SIGNING_IDENTITY" "$target"
}

# ── Phase 1: nested code (frameworks / helpers / XPC / bare Mach-O) — DEEPEST FIRST ──
# Everything embedded that is itself code: frameworks, dylibs/.so, XPC services, nested helper
# apps (e.g. Sparkle's Updater.app / Autoupdate, if/when Sparkle is added) AND bare Mach-O
# executables with no tell-tale extension. We scan the nested-code roots of BOTH the app and
# the appex — each is its own signing domain, and a mis-signed binary embedded in the appex
# silently breaks Quick Look registration. We sign deepest-path-first so every container is
# signed only after the code it embeds. The Quick Look appex and the top-level app are EXCLUDED
# here (they are bundles, not nested code) — they get their entitlements in phases 2 and 3.
is_macho() {
  case "$(file -b "$1" 2>/dev/null || true)" in
    *Mach-O*) return 0 ;;
    *)        return 1 ;;
  esac
}

echo "==> Phase 1: nested code (frameworks / helpers / XPC / bare Mach-O), deepest-first"
NESTED_LIST="$(mktemp)"
for base in "$APP_PATH" "$APPEX_PATH"; do
  for root in \
    "$base/Contents/Frameworks" \
    "$base/Contents/XPCServices" \
    "$base/Contents/Library" \
    "$base/Contents/Helpers"; do
    [ -d "$root" ] || continue
    # Code-bearing bundles (signed as a unit).
    find "$root" \( -name '*.framework' -o -name '*.xpc' -o -name '*.app' \) \
      -type d -print >> "$NESTED_LIST"
    # Loose binaries: named dylibs/.so plus any bare Mach-O executable.
    while IFS= read -r f; do
      case "$f" in
        *.dylib|*.so) printf '%s\n' "$f" >> "$NESTED_LIST" ;;
        *)            is_macho "$f" && printf '%s\n' "$f" >> "$NESTED_LIST" ;;
      esac
    done < <(find "$root" -type f -print)
  done
done

if [ -s "$NESTED_LIST" ]; then
  # De-dupe, then sort by path depth (slash count) descending → deepest first.
  while IFS= read -r item; do
    [ -e "$item" ] && sign_runtime "$item"
  done < <(sort -u "$NESTED_LIST" \
             | awk '{ n=gsub(/\//,"/"); print n"\t"$0 }' \
             | sort -rn -k1,1 | cut -f2-)
else
  echo "    (no embedded frameworks/helpers/XPC/bare Mach-O — nothing to sign in this phase)"
fi
rm -f "$NESTED_LIST"

# ── Phase 2: the Quick Look appex (sandboxed) ────────────────────────────────
echo "==> Phase 2: PreviewExtension.appex"
sign_bundle "$APPEX_PATH" "$APPEX_ENTITLEMENTS"

# ── Phase 3: the companion app (NOT sandboxed) ───────────────────────────────
echo "==> Phase 3: MD Preview.app"
sign_bundle "$APP_PATH" "$APP_ENTITLEMENTS"

# ── Verify ───────────────────────────────────────────────────────────────────
echo "==> Verifying signatures (codesign --verify --deep --strict)"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
codesign --verify --strict --verbose=2 "$APPEX_PATH"

# ── Release: signed entitlements must be authorized by the embedded profile ──
# Prints one array element per line (nothing when the key is absent).
plist_array() {
  local plist="$1" key="$2" i=0 item
  while item="$("$PLISTBUDDY" -c "Print :$key:$i" "$plist" 2>/dev/null)"; do
    printf '%s\n' "$item"
    i=$((i + 1))
  done
}

# The profile must list the certificate that actually signed the bundle: a rotated .p12 paired
# with profiles issued for the old certificate would otherwise pass the entitlement checks
# while the system rejects the profile at launch. Compares the SHA-256 of the signature's
# leaf certificate (DER) with each DeveloperCertificates entry of the decoded profile.
assert_profile_lists_signing_cert() {
  local bundle="$1" label="$2" profile_plist="$3"
  local prefix="$WORK_TMP/$label-signer" profile_cert="$WORK_TMP/$label-profile-cert"
  local leaf_sha count i b64 cert_sha

  rm -f "$prefix"*
  codesign -d --extract-certificates="$prefix" "$bundle" >/dev/null 2>&1 \
    || die "$label: could not extract the signing certificate chain."
  [ -s "${prefix}0" ] || die "$label: the signature carries no signing certificate (ad-hoc signature?)."
  leaf_sha="$(shasum -a 256 < "${prefix}0" | awk '{print $1}')"

  count="$(plutil -extract DeveloperCertificates raw -o - "$profile_plist" 2>/dev/null || true)"
  case "$count" in
    ''|*[!0-9]*|0) die "$label: embedded profile has no DeveloperCertificates." ;;
  esac
  i=0
  while [ "$i" -lt "$count" ]; do
    b64="$(plutil -extract "DeveloperCertificates.$i" raw -o - "$profile_plist" 2>/dev/null || true)"
    if [ -n "$b64" ] && decode_base64 "$b64" "$profile_cert"; then
      cert_sha="$(shasum -a 256 < "$profile_cert" | awk '{print $1}')"
      if [ "$cert_sha" = "$leaf_sha" ]; then
        echo "    $label: signing certificate (SHA-256 $leaf_sha) is listed in embedded.provisionprofile"
        return 0
      fi
    fi
    i=$((i + 1))
  done
  die "$label: the signing certificate (SHA-256 $leaf_sha) is not among the embedded profile's DeveloperCertificates — regenerate the provisioning profiles for this Developer ID certificate."
}

# Profile values may end in a `*` wildcard (e.g. "TEAMID.*"); everything else is exact.
profile_value_allows() {
  local allowed="$1" value="$2"
  case "$allowed" in
    *\*) [[ "$value" == "${allowed%\*}"* ]] ;;
    *)   [ "$allowed" = "$value" ] ;;
  esac
}

assert_profile_authorizes() {
  local bundle="$1" label="$2" profile="$1/Contents/embedded.provisionprofile"
  local profile_plist="$WORK_TMP/$label-profile.plist" signed_plist="$WORK_TMP/$label-signed.plist"
  local signed_app_id signed_team allowed_app_id allowed_team group allowed found
  local allowed_groups=()

  [ -f "$profile" ] || return 0
  security cms -D -i "$profile" > "$profile_plist" 2>/dev/null \
    || die "$label: embedded.provisionprofile is not a valid signed provisioning profile."
  codesign -d --entitlements - --xml "$bundle" > "$signed_plist" 2>/dev/null \
    || die "$label: could not read the signed entitlements."

  signed_app_id="$("$PLISTBUDDY" -c 'Print :com.apple.application-identifier' "$signed_plist" 2>/dev/null || true)"
  signed_team="$("$PLISTBUDDY" -c 'Print :com.apple.developer.team-identifier' "$signed_plist" 2>/dev/null || true)"
  allowed_app_id="$("$PLISTBUDDY" -c 'Print :Entitlements:com.apple.application-identifier' "$profile_plist" 2>/dev/null || true)"
  allowed_team="$("$PLISTBUDDY" -c 'Print :Entitlements:com.apple.developer.team-identifier' "$profile_plist" 2>/dev/null || true)"

  [ -n "$signed_app_id" ] || die "$label: signature has no com.apple.application-identifier entitlement."
  if [ -z "$allowed_app_id" ] || ! profile_value_allows "$allowed_app_id" "$signed_app_id"; then
    die "$label: signed application-identifier '$signed_app_id' is not allowed by the embedded profile ('$allowed_app_id')."
  fi
  if [ -z "$signed_team" ] || [ "$signed_team" != "$allowed_team" ]; then
    die "$label: signed team-identifier '$signed_team' does not match the embedded profile ('$allowed_team')."
  fi

  while IFS= read -r allowed; do
    allowed_groups+=("$allowed")
  done < <(plist_array "$profile_plist" 'Entitlements:com.apple.security.application-groups')
  while IFS= read -r group; do
    found=0
    for allowed in "${allowed_groups[@]+"${allowed_groups[@]}"}"; do
      if profile_value_allows "$allowed" "$group"; then
        found=1
        break
      fi
    done
    [ "$found" -eq 1 ] || die "$label: signed App Group '$group' is not authorized by the embedded profile."
  done < <(plist_array "$signed_plist" 'com.apple.security.application-groups')

  assert_profile_lists_signing_cert "$bundle" "$label" "$profile_plist"

  echo "    $label: $signed_app_id authorized by embedded.provisionprofile"
}

if [ "$CONFIG" = "release" ]; then
  echo "==> Checking signed entitlements against embedded provisioning profiles"
  assert_profile_authorizes "$APPEX_PATH" "PreviewExtension.appex"
  assert_profile_authorizes "$APP_PATH" "MD Preview.app"
fi

echo "==> Signature summary"
codesign -dvvv "$APP_PATH" 2>&1 \
  | grep -E 'Identifier|Authority|TeamIdentifier|flags|Runtime' || true

# Gatekeeper assessment is ADVISORY here: a Developer-ID build that has not yet been notarized
# is expected to be rejected by spctl. Full acceptance is asserted in scripts/notarize.sh after
# the DMG is notarized + stapled. We therefore do not fail the script on an spctl rejection.
echo "==> Gatekeeper assessment (advisory until notarized)"
if spctl --assess --type exec --verbose=2 "$APP_PATH" 2>&1; then
  echo "    spctl: accepted"
else
  echo "    note: spctl rejected — expected until notarized (run scripts/notarize.sh)."
fi

echo "==> Done. MD Preview.app is signed with the hardened runtime (inside-out)."
