# Working in this repository

Read [CONTRIBUTING.md](CONTRIBUTING.md) for the structure and architecture
constraints. This page covers how a change is verified, merged, and released.

## Verify

`scripts/verify.sh` defines a green tree. Commit your work, then run it before
you push. The CI jobs call the same script; the macOS jobs also run a headless
extension check.

- On macOS it runs everything. On other systems it runs everything except the
  Swift build and tests and says so. Do not claim that a Swift, XcodeGen, or
  entitlement change works on the strength of a Linux run; wait for both macOS
  CI jobs.
- It does not cover real Quick Look rendering. That is manual:
  [Quick Look QA checklist](docs/reference/quick-look-qa-checklist.md).
- Sections and details: [Run the tests](docs/how-to/run-the-tests.md).

Add a new check to `scripts/verify.sh`, not to the workflow YAML.

## Merge

- Merge to `main` only through a pull request, when all four CI jobs succeeded
  on the current head and the branch is up to date with `main`. A skipped,
  cancelled, queued, or refused job is not a pass.
- Check the latest CI run on `main` first. If it is red, merge only the fix.
- Before you merge a consequential change (security boundary, bridge contract,
  entitlements, signing, release tooling), get a read-only review of the actual
  diff from an independent reviewer. If an AI model wrote the change, use one
  from a different model family. Report findings you did not resolve.
- Do not put `[skip ci]` in a merge to `main`.

## CI

- `.github/workflows/ci.yml` runs on pull requests, pushes to `main`, and manual
  dispatch. Branch protection requires its jobs by name: `Bridge contract`,
  `Shared core (JS/TS)`, `macOS build & test (macos-15)`, and
  `macOS build & test (macos-26)`. Renaming or removing one blocks every pull
  request until a maintainer changes the protection.
- This repository is public. Use GitHub-hosted runners only, never self-hosted.
- Pin actions by full commit SHA.

## Release

- The release evidence is the CI run for the push to `main`, on the exact commit
  to be tagged, with all four jobs green.
- A `v*` tag starts signing and publication. Only a maintainer pushes one,
  following [Release a new version](docs/how-to/release-a-new-version.md).
