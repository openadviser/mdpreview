# Release a new version

This guide is for maintainers. It publishes a signed, notarized MD Preview
release on GitHub and updates the Homebrew cask. Contributors do not need any
of this to build or test the project.

The release runs in the `Release` GitHub Actions workflow
(`.github/workflows/release.yml`) when you push a tag named `v<version>`.

## Before you start

You need these in place once. Later releases reuse them.

Apple Developer setup:

- Explicit App IDs for `com.openadviser.mdpreview` and
  `com.openadviser.mdpreview.PreviewExtension`.
- The App Group `group.com.openadviser.mdpreview`, assigned to both App IDs.
- Developer ID provisioning profiles for both App IDs that include that App
  Group.
- A Developer ID Application certificate.
- An App Store Connect API key for notarization.

Store the following as GitHub Actions **environment secrets** under
**Settings → Environments → release**. Allow only tags matching `v*` and
require maintainer approval. Before approving a deployment, verify that the
tag points to the reviewed commit on `main` with passing CI. Do not approve
a workflow from a branch or an unreviewed tag.

| Secret | Contents |
|---|---|
| `DEVELOPER_ID_CERT` | Base64 of the Developer ID Application `.p12` |
| `DEVELOPER_ID_CERT_PASSWORD` | Password of that `.p12` |
| `TEAM_ID` | The 10-character Apple Developer Team ID that owns the App IDs, App Group, and profiles |
| `APP_PROVISIONING_PROFILE` | Base64 of the app's Developer ID provisioning profile |
| `APPEX_PROVISIONING_PROFILE` | Base64 of the extension's Developer ID provisioning profile |
| `ASC_KEY` | Contents of the App Store Connect API key (`.p8`) |
| `ASC_KEY_ID` | App Store Connect API key ID |
| `ASC_ISSUER_ID` | App Store Connect issuer ID |
| `HOMEBREW_TAP_TOKEN` | Fine-grained token for the Homebrew tap repository only, with **Contents** and **Pull requests** set to read and write. The workflow pushes a branch to the tap and opens the update pull request there (`bump-cask-pr --no-fork`), so it needs no fork permission. |

GitHub Actions variables:

| Variable | Example |
|---|---|
| `HOMEBREW_TAP_REPO` | `openadviser/homebrew-mdpreview` |
| `HOMEBREW_CASK_NAME` | `mdpreview` |

Never put secret values, certificates, provisioning profiles, or API keys in
the repository, build logs, issues, or pull requests.

If the cask does not exist in the Homebrew tap yet, this is the first release.
Follow [Bootstrap the Homebrew cask](#bootstrap-the-homebrew-cask-first-release-only)
before you push the tag.

## 1. Bump the version

Choose the version, for example `1.0.1`. It must be three numbers,
`MAJOR.MINOR.PATCH`, with no leading zeros. Pre-release suffixes such as
`-rc.1` and build metadata such as `+build` are not accepted: the workflow
publishes stable releases only, the version becomes the app's
`CFBundleShortVersionString`, which must be numeric, and the Homebrew cask has
no pre-release channel. The workflow refuses any tag that is not `v` followed
by such a version.

Set the version in both places that the workflow checks against the tag:

- `version` in `shared/package.json`. From `shared/`, this command also updates
  `shared/package-lock.json`:

  ```sh
  npm version 1.0.1 --no-git-tag-version
  ```

- `MARKETING_VERSION` in `apple/project.yml`:

  ```yaml
  MARKETING_VERSION: "1.0.1"
  ```

## 2. Date the changelog section

In [CHANGELOG.md](../../CHANGELOG.md):

1. Move the entries for this release from `## [Unreleased]` into a section
   headed exactly `## [<version>] - YYYY-MM-DD`, for example:

   ```markdown
   ## [1.0.1] - 2026-12-11
   ```

2. Make sure the section has content.
3. Add a link reference for the version at the bottom of the file, and update
   the `[Unreleased]` comparison link.

The workflow uses this section, without link references, as the GitHub release
notes. It stops when the section is missing, empty, or not dated, for example
`## [1.0.1] - Unreleased`.

## 3. Commit the release on a branch

Commit the version bump and the changelog on a release branch:

```sh
git switch -c release-1.0.1
git commit -am "Release 1.0.1"
```

## 4. Run the preflight checks

Use the Node.js version from `.nvmrc` (for example `nvm use`). From the release
commit, with no uncommitted changes:

```sh
cd shared
npm ci
npm audit --audit-level=high
npm run check:licenses
npm run typecheck
npm test
npm run build
MDPREVIEW_REQUIRE_DIST=1 npx vitest run test/build/dist-smoke.test.ts

cd ../apple
xcodegen generate
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview \
  -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test

cd ..
shellcheck scripts/*.sh
node scripts/gen-contract.mjs
git status --porcelain
```

Every command must succeed, and `git status --porcelain` must print nothing.
Output there means the build or the contract generator changed committed
files. Commit them to the release branch and run the checks again.

## 5. Complete manual QA

Build the release commit with
[Run the signing pipeline on your Mac](#run-the-signing-pipeline-on-your-mac),
so the app and the extension are Developer ID–signed with both provisioning
profiles embedded. An ad-hoc local build lacks the extension's App Group and
file-read entitlements and cannot sign off a release.

Walk the [Quick Look QA checklist](../reference/quick-look-qa-checklist.md) on
each supported macOS version, including settings sync, relative images, the
Quick Look to app handoff, editing, and exports.

## 6. Merge and wait for CI

Open a pull request and merge it to `main` after CI passes. Wait for the
post-merge checks on that exact commit, including both macOS jobs.

Before tagging, verify that the bridge contract, renderer and **both macOS
jobs** passed on the exact commit you intend to tag. A green Linux-only run
leaves the app and Swift tests unchecked. The release workflow does not run
the test suites itself.

## 7. Tag and push

Update your local `main` first, so the tag lands on the merged release commit:

```sh
git switch main
git pull --ff-only
git log -1 --oneline
```

Confirm that the commit shown is the merged release change. Then tag it and
push the tag:

```sh
git tag v1.0.1
git push origin v1.0.1
```

## 8. Watch the release workflow

The `Release` workflow runs on `macos-15` and stops at the first failed step:

1. Checks that the tag is `vMAJOR.MINOR.PATCH`. Any other tag, such as `v1.0`,
   `v01.0.0`, `v1.0.0-rc.1`, or `v1.0.0+build`, fails the run with **Release
   tag must be a stable vMAJOR.MINOR.PATCH (numeric, no leading zeros, no
   prerelease or build suffix), e.g. v1.0.0.**
2. Checks that `shared/package.json` and `MARKETING_VERSION` in
   `apple/project.yml` equal the tag version.
3. Extracts the dated `CHANGELOG.md` section.
4. Builds the renderer with the tag version and checks that the bundle's
   `manifest.json` reports it.
5. Archives the app unsigned in the Release configuration, with
   `MARKETING_VERSION` set to the tag and the workflow run number as the build
   number, and checks the built app's `CFBundleShortVersionString`.
6. Validates the provisioning profiles and embeds them in the app and the
   extension (`scripts/embed-provisioning-profiles.sh`).
7. Signs nested code, then the extension, then the app, with the hardened
   runtime (`scripts/codesign.sh`). It adds the `application-identifier` and
   `team-identifier` entitlements for `TEAM_ID`, checks the signed
   entitlements against each embedded profile, and checks that each profile
   lists the certificate that signed the bundle.
8. Notarizes and staples the app (`scripts/notarize.sh`).
9. Builds `mdpreview-<version>.dmg` from the stapled app (`scripts/make-dmg.sh`).
10. Signs the disk image with the same Developer ID certificate
    (`scripts/codesign.sh --dmg`).
11. Notarizes and staples the disk image, and verifies both the disk image and
    the app inside it. `scripts/notarize.sh` refuses a disk image that is not
    signed.
12. Uploads the disk image as a workflow artifact.
13. Publishes the GitHub release with the disk image. The notes are the
    changelog section followed by GitHub's generated notes.
14. Taps `HOMEBREW_TAP_REPO`, trusts the cask by its full name (for example
    `openadviser/mdpreview/mdpreview`), and opens a version bump pull request on
    the Homebrew tap with `brew bump-cask-pr`. Homebrew 7 does not load a cask
    from a third-party tap until it is trusted.

Each credential-dependent stage runs only when its whole set of credentials is
present:

| Stage | Needs |
|---|---|
| Sign (app and disk image) | `DEVELOPER_ID_CERT`, `DEVELOPER_ID_CERT_PASSWORD`, `TEAM_ID`, `APP_PROVISIONING_PROFILE`, `APPEX_PROVISIONING_PROFILE` |
| Notarize and publish | Sign, plus `ASC_KEY`, `ASC_KEY_ID`, `ASC_ISSUER_ID` |
| Homebrew bump | Notarize, plus `HOMEBREW_TAP_TOKEN`, `HOMEBREW_TAP_REPO`, `HOMEBREW_CASK_NAME` |

A partly configured set produces a warning and the stage is skipped. Without
notarization the workflow still uploads a disk image as a workflow artifact,
but it never publishes a GitHub release.

At the end of every run, including a failed one, the workflow writes a
**Release** table to the run summary. It lists each signing, notarization, disk
image, publishing, and Homebrew step with the step's actual outcome:

| Outcome | Meaning |
|---|---|
| `success` | The step ran and succeeded. |
| **`failure`** | The step ran and failed. |
| `cancelled` | The run was cancelled during the step. |
| `skipped (incomplete credential set)` | The step's credentials were not all present. Publishing shows `skipped (not notarized)`. |
| `skipped (an earlier step failed)` | The step's credentials were present, but an earlier step failed. |
| `not run` | The run stopped before the step was reached. |

Unless the Sparkle appcast is turned on, which is a deferred roadmap item, its
row shows `skipped (deferred roadmap; not enabled or incomplete set)`. The
heading shows the
version, or `(invalid tag)` when the tag failed validation.

## 9. Merge the Homebrew pull request

The workflow only opens the version bump pull request. Review and merge it in
the Homebrew tap repository (`HOMEBREW_TAP_REPO`). Until it is merged,
`brew install` and `brew upgrade` still install the previous version.

## 10. Verify the published release

Check the downloaded disk image:

```sh
codesign --verify --strict -vv mdpreview-1.0.1.dmg
spctl --assess --type open --context context:primary-signature -vv mdpreview-1.0.1.dmg
xcrun stapler validate mdpreview-1.0.1.dmg
```

Check each install method separately. Both put the app at
`/Applications/MD Preview.app`, and Homebrew refuses to install over an app it
did not install.

1. Install from the disk image, then run the checks below and the app's
   **Status › Run Self-Test**.
2. Quit MD Preview and move `/Applications/MD Preview.app` to the Trash. You
   can use a separate clean Mac for the Homebrew install instead.
3. Run `brew update` and `brew install --cask openadviser/mdpreview/mdpreview`,
   then run the same checks and the self-test again.

```sh
codesign --verify --deep --strict -vv "/Applications/MD Preview.app"
spctl --assess --type execute -vv "/Applications/MD Preview.app"
xcrun stapler validate "/Applications/MD Preview.app"
scripts/selftest.sh
```

## Bootstrap the Homebrew cask (first release only)

`brew bump-cask-pr` can only update a cask that already exists in the tap. The
workflow bumps the cask after it publishes the GitHub release, so on a first
release the bump step fails after the release is already public. To avoid that:

1. Before you push the tag, leave `HOMEBREW_TAP_TOKEN`, `HOMEBREW_TAP_REPO`, or
   `HOMEBREW_CASK_NAME` unset, so the workflow skips the cask bump.
2. After the release is published, download `mdpreview-<version>.dmg` from it
   and compute its checksum:

   ```sh
   shasum -a 256 mdpreview-1.0.0.dmg
   ```

3. Copy `homebrew/mdpreview.rb` into the tap as `Casks/mdpreview.rb` (Homebrew
   finds casks only in the tap's `Casks` folder). Set `version` to the released
   version and `sha256` to the checksum, then commit and push it to the tap's
   default branch before you test the install.
4. Set the Homebrew secret and variables, so later releases bump the cask
   automatically.

## Run the signing pipeline on your Mac

Use this when you need to reproduce or debug the release signing outside CI.
It uses the same scripts in the same order. Replace the version, paths, and
identities with your own.

```sh
VERSION=1.0.1
export TEAM_ID=ABCDE12345

(cd shared && npm ci && MDPREVIEW_VERSION="$VERSION" npm run build)
(cd apple && xcodegen generate)

xcodebuild -project apple/mdpreview.xcodeproj -scheme mdpreview \
  -configuration Release -derivedDataPath apple/build \
  -archivePath apple/build/mdpreview.xcarchive \
  -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  MARKETING_VERSION="$VERSION" archive

APP="apple/build/mdpreview.xcarchive/Products/Applications/MD Preview.app"

APP_PROVISIONING_PROFILE=/path/to/app.provisionprofile \
APPEX_PROVISIONING_PROFILE=/path/to/appex.provisionprofile \
  scripts/embed-provisioning-profiles.sh "$APP"

SIGNING_IDENTITY="Developer ID Application: Your Name (ABCDE12345)" \
  scripts/codesign.sh --config release "$APP"

ASC_KEYCHAIN_PROFILE=your-notarytool-profile scripts/notarize.sh "$APP"
scripts/make-dmg.sh "$APP" "apple/build/mdpreview-$VERSION.dmg"
SIGNING_IDENTITY="Developer ID Application: Your Name (ABCDE12345)" \
  scripts/codesign.sh --dmg "apple/build/mdpreview-$VERSION.dmg"
ASC_KEYCHAIN_PROFILE=your-notarytool-profile \
  scripts/notarize.sh "apple/build/mdpreview-$VERSION.dmg"
```

Notes:

- `scripts/codesign.sh --config release` requires `TEAM_ID`, must find
  `embedded.provisionprofile` in both the app and the extension, and fails if
  the signed entitlements are not allowed by those profiles. It also fails if
  a profile does not list the certificate you signed with, for example after
  you renew the Developer ID certificate. Regenerate both profiles for the new
  certificate.
- `scripts/codesign.sh --dmg` signs the disk image with the same identity.
  `scripts/notarize.sh` refuses a disk image that is not signed, because
  Gatekeeper checks the disk image's own signature.
- Instead of `SIGNING_IDENTITY`, you can set `DEVELOPER_ID_CERT` (a path to or
  base64 of a `.p12`) and `DEVELOPER_ID_CERT_PASSWORD`. The script imports the
  certificate into a temporary keychain.
- Instead of `ASC_KEYCHAIN_PROFILE`, `scripts/notarize.sh` accepts `ASC_KEY_ID`,
  `ASC_ISSUER_ID`, and `ASC_KEY` (a path to or the contents of the `.p8` key).
- Notarize the app before you build the disk image, so the app that Homebrew
  copies out of the disk image carries its own ticket.

See the [scripts reference](../reference/scripts.md) for every option.

## If a release is faulty

- Do not move or overwrite a published tag.
- Mark the release clearly on GitHub and, if needed, remove it from the
  recommended install path.
- Fix forward and publish a new patch version.
- If you suspect that a credential or certificate is compromised, revoke it
  immediately and follow [SECURITY.md](../../SECURITY.md).

## Related

- [Quick Look QA checklist](../reference/quick-look-qa-checklist.md)
- [Scripts reference](../reference/scripts.md)
- [Run the tests](run-the-tests.md)
- [Design decisions](../explanation/design-decisions.md)
