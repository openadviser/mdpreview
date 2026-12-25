#!/usr/bin/env bash
#
# verify.sh — the checks that define a green tree, for local use and CI.
#
# Usage: scripts/verify.sh [SECTION ...]
#
#   contract   Regenerate the Swift bridge mirror and fail if it drifted.
#   shell      ShellCheck, warnings and errors.
#   renderer   Clean install, audit, licenses, typecheck, tests, build,
#              built-bundle test, and drift of the committed build outputs.
#   swift      Generate the Xcode project, build the app, run the Swift tests.
#              macOS only; needs the web bundle that `renderer` builds.
#
# Without arguments, runs every section this machine can run: all four on
# macOS, everything except `swift` elsewhere. A missing tool is an error.
#
# Drift is judged against Git, as in CI, so commit your work before you run it.
# Compatible with the bash 3.2 that macOS ships.
set -euo pipefail

# An exported CDPATH could send `cd shared` to another checkout.
unset CDPATH
cd "$(dirname "${BASH_SOURCE[0]}")/.."

usage() {
  sed -n '3,19s/^# \{0,1\}//p' scripts/verify.sh
}

fail() {
  if [ "${GITHUB_ACTIONS:-}" = true ]; then
    echo "::error::$1"
  else
    echo "error: $1" >&2
  fi
  exit 1
}

# Print a step title, then run the command.
step() {
  echo
  echo "==> $1"
  shift
  "$@"
}

need() {
  command -v "$1" >/dev/null 2>&1 || fail "$1 is required for the '$2' checks. $3"
}

check_tools() {
  case "$1" in
    contract)
      need node contract "Install the Node.js version in .nvmrc."
      need git contract "Install Git."
      ;;
    shell)
      need shellcheck shell "Install ShellCheck (macOS: brew install shellcheck; Debian or Ubuntu: apt install shellcheck)."
      ;;
    renderer)
      need node renderer "Install the Node.js version in .nvmrc."
      need npm renderer "Install the Node.js version in .nvmrc."
      need git renderer "Install Git."
      ;;
    swift)
      [ "$(uname -s)" = Darwin ] || fail "The 'swift' checks need macOS. Elsewhere, rely on the macOS CI jobs."
      need xcodebuild swift "Install Xcode."
      need xcodegen swift "Install XcodeGen (brew install xcodegen)."
      ;;
  esac
}

# Fail with MESSAGE if any PATH differs from the commit, or is not in it.
check_drift() {
  local title=$1 message=$2 drift
  shift 2
  echo
  echo "==> $title"
  drift="$(git status --porcelain --untracked-files=all -- "$@")"
  if [ -n "$drift" ]; then
    printf '%s\n' "$drift"
    git --no-pager diff --stat HEAD -- "$@"
    fail "$message"
  fi
}

verify_contract() {
  local file
  for file in apple/Shared/BridgeContract.swift apple/contract-fields.generated.json; do
    git ls-files --error-unmatch -- "$file" >/dev/null 2>&1 \
      || fail "$file is not committed. Run 'node scripts/gen-contract.mjs' and commit the result."
  done
  step "Regenerate the bridge contract" node scripts/gen-contract.mjs
  check_drift "Bridge contract drift" \
    "Generated bridge contract is stale. Run 'node scripts/gen-contract.mjs' and commit the result." \
    apple/Shared/BridgeContract.swift apple/contract-fields.generated.json
}

verify_shell() {
  # ShellCheck releases disagree on info-level notes, so gate on warnings.
  step "ShellCheck" shellcheck --severity=warning scripts/*.sh
}

verify_renderer() {
  cd shared
  step "Install dependencies" npm ci
  step "Audit dependencies" npm audit --audit-level=high
  # Before the build, which regenerates the license file.
  step "Bundled third-party licenses" npm run check:licenses
  # A no-op until a lint script exists.
  step "Lint (if configured)" npm run lint --if-present
  step "Typecheck" npm run typecheck
  # Start without an old bundle, or `npm test` would test that one. The bundle
  # is an ignored build output and is rebuilt below.
  rm -rf dist/web
  step "Unit tests" npm test
  step "Build the web bundle" npm run build
  # `npm test` skipped this suite because no bundle existed yet; require it now.
  step "Built-bundle test" env MDPREVIEW_REQUIRE_DIST=1 \
    npx vitest run test/build/dist-smoke.test.ts
  cd ..

  # Committed build outputs, vendored from node_modules by `npm run build`.
  check_drift "Vendored asset drift" \
    "Vendored assets are stale. Run 'npm ci && npm run build' in shared/ and commit the result." \
    shared/assets shared/themes shared/THIRD_PARTY_LICENSES.txt
}

verify_swift() {
  # The extension embeds the bundle during the app build.
  [ -f shared/dist/web/preview.html ] \
    || fail "shared/dist/web is missing. Run 'scripts/verify.sh renderer' first."
  step "Generate the Xcode project" xcodegen generate --spec apple/project.yml
  # Unsigned, so no Apple credentials are needed. The per-test allowances make
  # xcodebuild stop a hung test and name it in the log.
  step "Build the app and run the Swift tests" xcodebuild \
    -project apple/mdpreview.xcodeproj \
    -scheme mdpreview \
    -configuration Debug \
    -derivedDataPath apple/build \
    -destination 'platform=macOS' \
    -test-timeouts-enabled YES \
    -default-test-execution-time-allowance 60 \
    -maximum-test-execution-time-allowance 120 \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    test
}

skipped_swift=false
if [ $# -eq 0 ]; then
  if [ "$(uname -s)" = Darwin ]; then
    set -- contract shell renderer swift
  else
    set -- contract shell renderer
    skipped_swift=true
  fi
fi

# Reject bad arguments and missing tools before any slow work.
for section in "$@"; do
  case "$section" in
    contract | shell | renderer | swift) check_tools "$section" ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "verify: unknown section: $section" >&2
      usage >&2
      exit 2
      ;;
  esac
done

for section in "$@"; do
  "verify_$section"
done

echo
echo "verify: passed: $*"
if [ "$skipped_swift" = true ]; then
  echo "verify: NOT RUN: swift. Swift changes are proven only by the macOS CI jobs or a run on a Mac."
fi
