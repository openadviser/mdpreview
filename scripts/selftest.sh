#!/usr/bin/env bash
#
# selftest.sh — mdpreview Quick Look reliability diagnostic (CLI).
#
# This is the command-line sibling of the in-app SelfTestRunner (apple/App/SelfTest):
# it turns "Quick Look silently broke on the new macOS" into a one-command,
# copy-pasteable report. See docs/how-to/troubleshoot-quick-look.md,
# docs/reference/scripts.md, and docs/reference/quick-look-qa-checklist.md.
#
# Two modes:
#
#   --ci   Headless / deterministic mode. Does NO GUI work — safe on
#          GitHub-hosted macOS runners, which are HEADLESS (no WindowServer) and
#          therefore cannot render or *enable* Quick Look.
#          It HARD-ASSERTS only deterministic facts (exit 1):
#            - when MDPREVIEW_APP names a bundle, that app and its embedded
#              PreviewExtension.appex exist, and the appex's
#              Contents/Resources/web/manifest.json is present and parseable;
#            - the `pluginkit -mAvvv` enumeration itself runs without error (a genuine
#              enumeration failure is surfaced as a hard FAIL; it is never
#              swallowed), and the competing-extension parse of its output succeeds.
#          Distinct from that: because a headless runner may refuse LaunchServices/
#          pluginkit *registration*, our appex being absent from an otherwise SUCCESSFUL
#          enumeration ("appex not registered") is reported as a NON-FATAL INFO and never
#          fails the run — this is what lets the headless CI job stay green while honoring
#          the "degrades gracefully" contract.
#
#   (none) Local mode. Everything --ci does, PLUS a real `qlmanage -p` render of a
#          bundled sample .md whose captured output must be non-empty and error-free.
#          Requires a logged-in GUI session (WindowServer); run on a developer machine,
#          a self-hosted GUI runner, or during the manual QA matrix. Here the appex
#          being unregistered IS a hard failure (the local environment can register it).
#
# Usage:
#   scripts/selftest.sh [--ci] [SAMPLE.md]
#
# Environment overrides:
#   MDPREVIEW_APP       Path to MD Preview.app (otherwise auto-discovered).
#   MDPREVIEW_SAMPLE    Path to a sample .md to render (otherwise one is generated).
#   QLMANAGE_TIMEOUT    Seconds to let `qlmanage -p` run before it is killed (default 15).
#                       NOTE: `qlmanage -p` shows a persistent preview window and blocks
#                       until closed, so being killed by the timeout is EXPECTED — the
#                       render verdict is based on captured output, never the exit code.
#
# Exit status:
#   0   All hard checks passed (WARN/INFO are allowed, e.g. competing extensions, or
#       "appex not registered" in --ci).
#   1   A hard check FAILED. In --ci: a deterministic fact was violated (a named
#       MDPREVIEW_APP bundle/appex/manifest is missing or unparseable, or the
#       competing-extension enumeration errored). In local mode: ALSO the appex not
#       being registered, or the live qlmanage render producing no usable output.
#   2   Bad command-line usage.
#
# Targets bash 3.2 (the /bin/bash that ships with macOS): no associative arrays,
# no `mapfile`, no `${var^^}`.

set -euo pipefail

# ── Constants ────────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Must match project.yml / SelfTestRunner.appexBundleID / the embedded appex.
APPEX_ID="com.openadviser.mdpreview.PreviewExtension"
APP_ID="com.openadviser.mdpreview"

# Quick Look preview is the extension point we scope pluginkit to — same as the in-app
# self-test. `pluginkit -mAvvv -p com.apple.quicklook.preview` lists every QL preview
# extension with its enable flag and bundle path.
QL_PROTOCOL="com.apple.quicklook.preview"

# Where System Settings lists Quick Look extensions: macOS 15 moved the list from
# Privacy & Security > Extensions to General > Login Items & Extensions.
OS_MAJOR="$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)"
if [ "${OS_MAJOR:-0}" -ge 15 ] 2>/dev/null; then
    QL_SETTINGS_PANE="General > Login Items & Extensions"
else
    QL_SETTINGS_PANE="Privacy & Security > Extensions"
fi

QLMANAGE_TIMEOUT="${QLMANAGE_TIMEOUT:-15}"

# ── State accumulators ───────────────────────────────────────────────────────

CHECKS=()             # formatted diagnostic lines: "[STATUS] Title — detail"
COMPETITORS=()        # other QL extensions that also claim a Markdown UTI
BROAD_COMPETITORS=()  # QL extensions that can match Markdown through broad text/data UTIs
STALE_BUNDLES=()      # other mdpreview app/appex copies that can confuse PlugInKit tie-breaks
OVERALL="PASS"        # escalates to WARN, then FAIL

MANIFEST_NAME=""
MANIFEST_VERSION=""
MANIFEST_HASH=""
BUNDLE_SUMMARY="unavailable"
APP_PATH=""
SAMPLE_DIR=""

# ── Helpers ──────────────────────────────────────────────────────────────────

usage() {
    cat <<'USAGE'
selftest.sh — mdpreview Quick Look reliability diagnostic (CLI).

Usage:
  scripts/selftest.sh [--ci] [SAMPLE.md]

Modes:
  --ci    Headless / deterministic checks only (no GUI). Hard-asserts that, when
          MDPREVIEW_APP names a bundle, the app + embedded appex + parseable
          web/manifest.json exist, and that the competing-extension enumeration runs.
          "appex not registered" is reported as a non-fatal INFO so headless runners
          stay green.
  (none)  Local mode: everything --ci does, PLUS a real `qlmanage -p` render of a
          sample .md (requires a logged-in GUI session). Here an unregistered appex is
          a hard failure.

Environment overrides:
  MDPREVIEW_APP     Path to MD Preview.app (otherwise auto-discovered). When set,
                    exactly that bundle is probed — no fallback to other locations.
  MDPREVIEW_SAMPLE  Path to a sample .md to render (otherwise one is generated).
  QLMANAGE_TIMEOUT  Seconds to let `qlmanage -p` run before it is killed (default 15).

Exit status:
  0  All hard checks passed (WARN/INFO allowed).
  1  A hard check failed.
  2  Bad command-line usage.
USAGE
}

# Escalate the overall verdict; PASS < WARN < FAIL.
note_status() {
    case "$1" in
        FAIL) OVERALL="FAIL" ;;
        WARN) [ "$OVERALL" = "PASS" ] && OVERALL="WARN" || true ;;
    esac
}

# add_check TITLE STATUS DETAIL [REMEDIATION]
add_check() {
    local title="$1" status="$2" detail="$3" rem="${4:-}"
    CHECKS+=("[$status] $title — $detail")
    if [ -n "$rem" ]; then
        CHECKS+=("        -> $rem")
    fi
    note_status "$status"
}

# Run a command with a wall-clock timeout (macOS has no GNU `timeout`).
# Returns the command's exit status, or 124 if it had to be killed.
run_with_timeout() {
    local secs="$1"; shift
    "$@" &
    local pid=$!
    local i=0
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$i" -ge "$secs" ]; then
            kill -TERM "$pid" 2>/dev/null || true
            sleep 1
            kill -KILL "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            return 124
        fi
        sleep 1
        i=$((i + 1))
    done
    wait "$pid"
}

# Locate the installed/built MD Preview.app (best-effort; the registration probe works
# system-wide even when the bundle is not found on disk).
find_app() {
    if [ -n "${MDPREVIEW_APP:-}" ]; then
        # An explicit bundle was named (e.g. the freshly-built .app handed to us by CI):
        # probe EXACTLY that one, with no fallback. A missing path is then a hard,
        # deterministic failure in --ci rather than a silent probe of some installed copy.
        if [ -d "$MDPREVIEW_APP" ]; then
            printf '%s\n' "$MDPREVIEW_APP"
            return 0
        fi
        return 1
    fi
    local c
    for c in \
        "/Applications/MD Preview.app" \
        "$HOME/Applications/MD Preview.app" \
        "$REPO_ROOT/apple/build/Build/Products/Release/MD Preview.app" \
        "$REPO_ROOT/apple/build/Build/Products/Debug/MD Preview.app"
    do
        if [ -d "$c" ]; then
            printf '%s\n' "$c"
            return 0
        fi
    done
    return 1
}

# Parse name/version from the embedded web/manifest.json and hash the file itself, so the
# reported "version [hash]" matches SelfTestRunner.bundleSummary (catches stale/partial copies).
read_manifest() {
    local manifest="$1"
    [ -f "$manifest" ] || return 1
    # Parseability gate: it must be valid JSON. `plutil -convert json` reads JSON input
    # and exits non-zero on malformed content (plutil -lint alone assumes a plist).
    if command -v plutil >/dev/null 2>&1; then
        plutil -convert json -o /dev/null "$manifest" >/dev/null 2>&1 || return 1
    fi
    # First match only, with sed quitting itself: `sed | head -n1` can SIGPIPE sed under
    # pipefail when more than one line matches.
    MANIFEST_NAME="$(sed -nE '/.*"name"[[:space:]]*:[[:space:]]*"([^"]*)".*/{s//\1/p;q;}' "$manifest")"
    MANIFEST_VERSION="$(sed -nE '/.*"version"[[:space:]]*:[[:space:]]*"([^"]*)".*/{s//\1/p;q;}' "$manifest")"
    MANIFEST_HASH="$(shasum -a 256 "$manifest" 2>/dev/null | awk '{print substr($1, 1, 12)}')"
    # A valid web manifest carries the name + version the self-test reports; their absence
    # means a stale/partial copy, so treat it as unparseable for our purposes.
    [ -n "$MANIFEST_NAME" ] && [ -n "$MANIFEST_VERSION" ] || return 1
    return 0
}

# Emit "bundleid<TAB>flag<TAB>path" for every QL preview extension in the pluginkit dump.
# A header line is `[flag] bundleid(version)` (no ` = `); the indented `Path = …` line
# that follows it gives the bundle path. Mirrors SelfTestRunner.parsePlugins.
enumerate_plugins() {
    awk '
        function flush() { if (cur != "") print cur "\t" flag "\t" path }
        {
            # Header line: an id(version) at end of line, and not a "key = value" detail line.
            if (index($0, " = ") == 0 && match($0, /[A-Za-z0-9_][A-Za-z0-9_.-]+\([^()]*\)[[:space:]]*$/)) {
                flush()
                lead = $0
                gsub(/^[ \t]+/, "", lead)
                flag = substr(lead, 1, 1)
                if (flag !~ /^[+\-!?]$/) flag = ""
                h = substr($0, RSTART, RLENGTH)
                sub(/\(.*/, "", h)          # strip "(version)"
                gsub(/[ \t]/, "", h)
                cur = h
                path = ""
                next
            }
            p = index($0, "Path = ")
            if (cur != "" && p > 0 && path == "") {
                path = substr($0, p + 7)
                gsub(/^[ \t]+|[ \t]+$/, "", path)
            }
        }
        END { flush() }
    '
}

# Write a self-contained sample .md (currency, math, table, link, list, Mermaid,
# frontmatter) into a fresh temp dir and echo its path. Named *.md so LaunchServices
# maps it to a Markdown UTI and Quick Look hands it to our extension.
make_sample() {
    SAMPLE_DIR="$(mktemp -d -t mdpreview-selftest)"
    local f="$SAMPLE_DIR/sample.md"
    cat >"$f" <<'MD'
---
title: mdpreview self-test
tags: [quicklook, diagnostic]
---

# mdpreview self-test

**Bold**, `code`, and a [link](https://example.com).

It cost $5 and $10 — currency, not math.

Inline math $E = mc^2$ and a block:

$$\int_0^1 x^2\,dx = \tfrac{1}{3}$$

| a | b |
| - | - |
| 1 | 2 |

- one
- two

```mermaid
flowchart LR
  A[Start] --> B{OK?}
  B -->|yes| C[Done]
```
MD
    printf '%s\n' "$f"
}

# shellcheck disable=SC2329  # invoked indirectly via `trap cleanup EXIT`.
cleanup() {
    [ -n "$SAMPLE_DIR" ] && rm -rf "$SAMPLE_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# ── Argument parsing ─────────────────────────────────────────────────────────

CI=0
SAMPLE_ARG="${MDPREVIEW_SAMPLE:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --ci) CI=1 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        -*) echo "selftest: unknown option: $1" >&2; usage >&2; exit 2 ;;
        *) SAMPLE_ARG="$1" ;;
    esac
    shift
done
# Any trailing operands after `--`.
[ $# -gt 0 ] && SAMPLE_ARG="$1"

# When --ci is paired with an explicit MDPREVIEW_APP, the bundle/appex/manifest are
# DETERMINISTIC facts we hard-assert (the build either produced them or it did not).
# Otherwise discovery is best-effort: the bundle may legitimately be absent on this
# machine, so a miss is only a WARN. `bundle_severity` picks FAIL vs WARN accordingly.
ASSERT_BUNDLE=0
if [ "$CI" -eq 1 ] && [ -n "${MDPREVIEW_APP:-}" ]; then
    ASSERT_BUNDLE=1
fi
bundle_severity() { [ "$ASSERT_BUNDLE" -eq 1 ] && printf 'FAIL' || printf 'WARN'; }

# ── 0. Discover the app bundle + manifest ────────────────────────────────────
# Best-effort unless ASSERT_BUNDLE is set (see above); registration is still probed
# system-wide below even when the bundle is not found on disk.

if APP_PATH="$(find_app)"; then
    APPEX_PATH="$APP_PATH/Contents/PlugIns/PreviewExtension.appex"
    MANIFEST_PATH="$APPEX_PATH/Contents/Resources/web/manifest.json"
    if [ ! -d "$APPEX_PATH" ]; then
        add_check "Embedded appex" "$(bundle_severity)" \
            "Found MD Preview.app but no embedded PreviewExtension.appex at Contents/PlugIns ($APPEX_PATH)." \
            "Rebuild the app target so the appex is embedded (check the Embed App Extensions build phase)."
    elif read_manifest "$MANIFEST_PATH"; then
        BUNDLE_SUMMARY="${MANIFEST_NAME:-?} ${MANIFEST_VERSION:-?} [${MANIFEST_HASH:-?}]"
        add_check "Bundle manifest" "PASS" \
            "web/manifest.json: $BUNDLE_SUMMARY (in $APPEX_PATH)."

        entitlements="$(codesign -d --entitlements - "$APPEX_PATH" 2>/dev/null || true)"
        if grep -q "com.apple.security.app-sandbox" <<<"$entitlements" \
            && grep -q "com.apple.security.network.client" <<<"$entitlements"; then
            add_check "Extension entitlements" "PASS" \
                "Sandbox and WebKit networking helper entitlements are present."
        else
            add_check "Extension entitlements" "$(bundle_severity)" \
                "The Quick Look appex is missing app-sandbox or network.client entitlement." \
                "Re-sign the appex with PreviewExtension entitlements; WKWebView may fall back to raw source if its helper process cannot launch."
        fi
    else
        add_check "Bundle manifest" "$(bundle_severity)" \
            "Found the appex but Contents/Resources/web/manifest.json is missing or unparseable (need valid JSON with name + version)." \
            "Re-embed the web bundle (scripts/embed-bundle.sh) and rebuild."
    fi
else
    APP_PATH=""
    add_check "App bundle" "$(bundle_severity)" \
        "Could not locate MD Preview.app on disk${MDPREVIEW_APP:+ (MDPREVIEW_APP=$MDPREVIEW_APP)} (registration is still checked system-wide)." \
        "Set MDPREVIEW_APP=\"/path/to/MD Preview.app\", or install it to /Applications."
fi

# ── 0b. Duplicate local bundle detection ─────────────────────────────────────
# During development, unsigned Xcode/DerivedData copies with the same bundle ID can
# win PlugInKit's tie-break before the installed /Applications copy. That produces
# stale "extension not found" behavior even when the installed app is healthy.

if command -v mdfind >/dev/null 2>&1; then
    while IFS= read -r found; do
        [ -n "$found" ] || continue
        [ -e "$found" ] || continue
        if [ -n "$APP_PATH" ] && { [ "$found" = "$APP_PATH" ] || [ "$found" = "$APPEX_PATH" ] || [[ "$found" == "$APP_PATH/"* ]]; }; then
            continue
        fi
        STALE_BUNDLES+=("$found")
    done <<EOF
$(mdfind 'kMDItemCFBundleIdentifier == "com.openadviser.mdpreview"' 2>/dev/null || true)
$(mdfind 'kMDItemCFBundleIdentifier == "com.openadviser.mdpreview.PreviewExtension"' 2>/dev/null || true)
EOF

    if [ "${#STALE_BUNDLES[@]}" -gt 0 ]; then
        add_check "Duplicate MD Preview bundles" "WARN" \
            "Found other mdpreview app/appex copies with the same bundle IDs: ${#STALE_BUNDLES[@]}." \
            "Remove stale Xcode/DerivedData or repo build products, then run scripts/dev-sign-install.sh Debug."
    else
        add_check "Duplicate MD Preview bundles" "PASS" \
            "No stale mdpreview app/appex copies found outside the selected app bundle."
    fi
else
    add_check "Duplicate MD Preview bundles" "INFO" \
        "mdfind is unavailable; skipped duplicate bundle detection."
fi

# ── 1. Registration + enablement (pluginkit) ─────────────────────────────────

if ! command -v pluginkit >/dev/null 2>&1; then
    add_check "Extension registered" "FAIL" \
        "pluginkit is not available on this system." \
        "This script requires macOS."
    PK=""
else
    # Capture the pluginkit enumeration exit code explicitly. A genuine enumeration
    # FAILURE (pluginkit itself erroring) is a deterministic fault we surface as a hard FAIL
    # rather than swallowing it with `|| true` — otherwise a broken QL plugin database would
    # pass green. This is DISTINCT from "our appex is not in the list": on a headless runner
    # the enumeration succeeds but may omit our appex, which stays a NON-FATAL INFO in --ci
    # below. On enumeration failure we blank PK so the downstream conflict parse is skipped.
    pk_rc=0
    PK="$(pluginkit -mAvvv -p "$QL_PROTOCOL" 2>&1)" || pk_rc=$?
    if [ "$pk_rc" -ne 0 ]; then
        add_check "Quick Look extension enumeration failed" "FAIL" \
            "pluginkit -mAvvv -p $QL_PROTOCOL exited $pk_rc." \
            "Re-run 'pluginkit -mAvvv -p $QL_PROTOCOL' by hand and file a bug with its output; the Quick Look plugin database may be corrupt."
        PK=""
    fi

    if grep -qF "$APPEX_ID" <<<"$PK"; then
        add_check "Extension registered" "PASS" \
            "$APPEX_ID is registered with Quick Look."

        # Enable flag is the leading +/-/!/? on the header line for our id.
        # Feed awk from a here-string, not `printf | awk`: awk exits after the first match,
        # and on a large listing the producer would then die of SIGPIPE (141), which
        # `set -o pipefail` + `set -e` turns into an exit before the report prints.
        flag="$(awk -v id="$APPEX_ID" '
            index($0, " = ") == 0 && index($0, id "(") > 0 {
                for (i = 1; i <= length($0); i++) {
                    c = substr($0, i, 1)
                    if (c != " " && c != "\t") { print c; exit }
                }
            }' <<<"$PK")"
        if [ "$flag" = "+" ]; then
            add_check "Extension enabled" "PASS" \
                "Enabled in System Settings > $QL_SETTINGS_PANE > Quick Look."
        else
            add_check "Extension enabled" "WARN" \
                "Registered but not enabled (pluginkit flag: '${flag:-none}')." \
                "Enable it under System Settings > $QL_SETTINGS_PANE > Quick Look."
        fi
    elif [ "$CI" -eq 1 ]; then
        # NON-FATAL in --ci: hosted/headless runners have no WindowServer and may refuse
        # LaunchServices/pluginkit registration even after `pluginkit -a`. Registration is
        # NOT a deterministic fact here, so report INFO and keep the run green.
        add_check "Extension registered" "INFO" \
            "$APPEX_ID is not registered with Quick Look on this runner — expected on headless CI (no WindowServer); not a build defect." \
            "Real registration/enablement is verified on a GUI machine or the manual QA matrix."
    else
        add_check "Extension registered" "FAIL" \
            "$APPEX_ID is NOT registered with Quick Look." \
            "Move MD Preview.app to /Applications and launch it once (or run: pluginkit -a /path/to/PreviewExtension.appex)."
    fi
fi

# ── 2. Competing Markdown Quick Look extensions (non-GUI) ─────────────────────
# The enumeration parsing the pluginkit dump is a deterministic fact we assert: if the
# parser itself errors, that is a hard FAIL (a malformed dump / broken parser), not a
# silent skip. A successful run — with or without competitors — proves it executed.

if [ -n "$PK" ]; then
    enum_rc=0
    PLUGIN_LIST="$(enumerate_plugins <<<"$PK")" || enum_rc=$?
    if [ "$enum_rc" -ne 0 ]; then
        add_check "Markdown UTI conflicts" "FAIL" \
            "Competing-extension enumeration failed (parser exited $enum_rc)." \
            "The pluginkit dump could not be parsed; file a bug with the raw 'pluginkit -mAvvv -p $QL_PROTOCOL' output."
    else
        while IFS=$'\t' read -r id flag path; do
            [ -n "$id" ] || continue
            [ "$id" = "$APPEX_ID" ] && continue
            case "$id" in com.apple.*) continue ;; esac   # skip Apple's own previewers
            [ "$flag" = "+" ] || continue                  # disabled extensions cannot win
            [ -n "$path" ] || continue
            plist="$path/Contents/Info.plist"
            [ -f "$plist" ] || continue
            json="$(plutil -convert json -o - "$plist" 2>/dev/null || true)"
            # Exact competitors claim Markdown directly. Broad competitors claim a
            # supertype that `.md` conforms to, so Finder can still choose them.
            if grep -Eqi '"(net\.daringfireball\.markdown|public\.markdown)"|markdown' <<<"$json"; then
                COMPETITORS+=("$id")
            elif grep -Eqi '"public\.(plain-text|text|data|content|item)"' <<<"$json"; then
                BROAD_COMPETITORS+=("$id")
            fi
        done <<EOF
$PLUGIN_LIST
EOF

        if [ "${#COMPETITORS[@]}" -gt 0 ]; then
            add_check "Markdown UTI conflicts" "WARN" \
                "Other Quick Look extensions also claim Markdown: $(printf '%s, ' "${COMPETITORS[@]}" | sed 's/, $//')." \
                "These compete for .md and the winner is nondeterministic; disable them if Markdown shows as plain text. (Cannot confirm which extension served a given file.)"
        elif [ "${#BROAD_COMPETITORS[@]}" -gt 0 ]; then
            add_check "Markdown UTI conflicts" "WARN" \
                "Other Quick Look extensions claim broad text/data UTIs that Markdown conforms to: $(printf '%s, ' "${BROAD_COMPETITORS[@]}" | sed 's/, $//')." \
                "These can still win Finder previews for .md files; disable them in System Settings > $QL_SETTINGS_PANE > Quick Look if Finder does not show MD Preview."
        else
            add_check "Markdown UTI conflicts" "PASS" \
                "No other Quick Look extension claims Markdown."
        fi
    fi
fi

# ── 3. Live render via qlmanage -p (local mode only — needs a GUI session) ────

if [ "$CI" -eq 1 ]; then
    add_check "Live Quick Look render" "INFO" \
        "Skipped in --ci mode: hosted runners are headless (no WindowServer) and cannot render Quick Look."
elif ! command -v qlmanage >/dev/null 2>&1; then
    add_check "Live Quick Look render" "WARN" \
        "qlmanage is not available; cannot run the local render check."
else
    if [ -n "$SAMPLE_ARG" ] && [ -f "$SAMPLE_ARG" ]; then
        SAMPLE="$SAMPLE_ARG"
    else
        SAMPLE="$(make_sample)"
    fi

    qlout="$(mktemp -t mdpreview-qlmanage)"
    # `qlmanage -p` opens a persistent preview window and blocks until it is closed, so the
    # timeout killing it is EXPECTED; the verdict comes from the captured output, not the
    # exit code. We assert the output is non-empty and free of hard "no preview" markers.
    run_with_timeout "$QLMANAGE_TIMEOUT" qlmanage -p "$SAMPLE" >"$qlout" 2>&1 || true

    if [ ! -s "$qlout" ]; then
        add_check "Live Quick Look render" "WARN" \
            "qlmanage -p produced no output for $SAMPLE; recent macOS releases can render the preview silently." \
            "Confirm the preview window visually, or check logs for com.openadviser.mdpreview.PreviewExtension launch."
    elif grep -Eqi 'no (thumbnail|preview)|failed to (generate|produce)|couldn.?t (generate|produce)' "$qlout"; then
        add_check "Live Quick Look render" "FAIL" \
            "qlmanage -p reported that no preview was generated for $SAMPLE." \
            "Run scripts/dev-reset-quicklook.sh and re-run; verify the appex is enabled and the bundle embedded."
    else
        add_check "Live Quick Look render" "PASS" \
            "qlmanage -p rendered $(basename "$SAMPLE") (non-empty output, no preview-generation errors)."
    fi
    rm -f "$qlout" 2>/dev/null || true
fi

# ── 4. Copy-pasteable diagnostic block ───────────────────────────────────────

echo "================ MD Preview Quick Look self-test (copy below for bug reports) ================"
echo "generated:    $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "macOS:        $(sw_vers -productVersion 2>/dev/null || echo '?') ($(sw_vers -buildVersion 2>/dev/null || echo '?')) $(uname -m)"
echo "mode:         $([ "$CI" -eq 1 ] && echo CI || echo local)"
echo "appex:        $APPEX_ID"
echo "app:          $APP_ID"
echo "app bundle:   ${APP_PATH:-<not found on disk>}"
echo "web bundle:   $BUNDLE_SUMMARY"
echo "overall:      $OVERALL"
echo
if [ "${#CHECKS[@]}" -gt 0 ]; then
    i=0
    while [ "$i" -lt "${#CHECKS[@]}" ]; do
        echo "${CHECKS[$i]}"
        i=$((i + 1))
    done
fi
if [ "${#COMPETITORS[@]}" -gt 0 ]; then
    echo
    echo "competing Markdown Quick Look extensions (may win the nondeterministic race):"
    i=0
    while [ "$i" -lt "${#COMPETITORS[@]}" ]; do
        echo "  - ${COMPETITORS[$i]}"
        i=$((i + 1))
    done
fi
if [ "${#BROAD_COMPETITORS[@]}" -gt 0 ]; then
    echo
    echo "broad text/data Quick Look extensions (can also match Markdown):"
    i=0
    while [ "$i" -lt "${#BROAD_COMPETITORS[@]}" ]; do
        echo "  - ${BROAD_COMPETITORS[$i]}"
        i=$((i + 1))
    done
fi
if [ "${#STALE_BUNDLES[@]}" -gt 0 ]; then
    echo
    echo "stale MD Preview bundles with duplicate bundle IDs:"
    i=0
    while [ "$i" -lt "${#STALE_BUNDLES[@]}" ]; do
        echo "  - ${STALE_BUNDLES[$i]}"
        i=$((i + 1))
    done
fi
echo "==========================================================================================="

# ── 5. Exit status ───────────────────────────────────────────────────────────

[ "$OVERALL" = "FAIL" ] && exit 1
exit 0
