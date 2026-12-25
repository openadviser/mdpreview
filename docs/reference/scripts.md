# Scripts

This page describes every tool in `scripts/` and the npm scripts of the renderer package in `shared/`. Run the shell scripts from the repository root. They require macOS, except `verify.sh`, which runs anywhere and skips the Swift checks outside macOS.

For tasks that use these tools, see [Build from source](../how-to/build-from-source.md), [Run the tests](../how-to/run-the-tests.md), [Sign and install a local build](../how-to/sign-and-install-a-local-build.md), [Troubleshoot Quick Look](../how-to/troubleshoot-quick-look.md), and [Release a new version](../how-to/release-a-new-version.md).

## Overview

| Script | Purpose | Used by |
|---|---|---|
| [`verify.sh`](#verifysh) | Run the checks that define a green tree. | CI, developers |
| [`selftest.sh`](#selftestsh) | Diagnose Quick Look registration and rendering. | CI (`--ci`), developers, QA |
| [`dev-reset-quicklook.sh`](#dev-reset-quicklooksh) | Clear Quick Look caches and restart `quicklookd`. | Developers |
| [`dev-sign-install.sh`](#dev-sign-installsh) | Build, ad-hoc sign, and install a local copy. | Developers |
| [`embed-bundle.sh`](#embed-bundlesh) | Copy the web bundle into the Quick Look extension. | Xcode build phase |
| [`gen-contract.mjs`](#gen-contractmjs) | Generate the Swift bridge contract from the TypeScript contract. | Developers, CI |
| [`embed-provisioning-profiles.sh`](#embed-provisioning-profilessh) | Validate and embed Developer ID provisioning profiles. | Release workflow |
| [`codesign.sh`](#codesignsh) | Sign the app and extension, or the disk image, with a Developer ID. | Release workflow |
| [`notarize.sh`](#notarizesh) | Notarize, staple, and verify an app or disk image. | Release workflow |
| [`make-dmg.sh`](#make-dmgsh) | Build the distributable disk image. | Release workflow |
| [`make-appcast.sh`](#make-appcastsh) | Generate a Sparkle appcast. | Release workflow, off by default |

Release order: `embed-provisioning-profiles.sh`, `codesign.sh`, `notarize.sh` on the app, `make-dmg.sh`, `codesign.sh --dmg` on the disk image, `notarize.sh` on the disk image.

Unless stated otherwise, a script exits with status 0 on success and a non-zero status on an error. `codesign.sh`, `embed-bundle.sh`, `embed-provisioning-profiles.sh`, `make-dmg.sh`, and `notarize.sh` start their own error messages with `error:` and exit with status 1. `make-appcast.sh` starts its error messages with `make-appcast:`. `dev-sign-install.sh` prints `ERROR:` when the signed extension lacks its entitlements. `selftest.sh` prints `selftest: unknown option:` for an invalid option. `gen-contract.mjs` reports errors as an uncaught exception, so Node prints a stack trace. A missing required environment variable in `embed-provisioning-profiles.sh` or `make-appcast.sh` is reported by the shell as `<VARIABLE>: <message>`. Because the shell scripts run with `set -euo pipefail`, a failing command can also end a script with that command's own non-zero status.

## verify.sh

Runs the checks that the CI jobs share with a local run. See [Run the tests](../how-to/run-the-tests.md#run-everything).

```sh
scripts/verify.sh [SECTION ...]
```

| Section | Checks | Needs |
|---|---|---|
| `contract` | Runs `gen-contract.mjs` and fails if a generated file differs from the commit or is missing from it. | Node.js |
| `shell` | `shellcheck --severity=warning scripts/*.sh` | ShellCheck |
| `renderer` | `npm ci`, audit, licenses, lint if configured, typecheck, tests, build, built-bundle test, drift of the vendored files. Replaces `shared/node_modules` and `shared/dist/web`. | Node.js and npm, network |
| `swift` | Generates the Xcode project, builds the unsigned Debug app into `apple/build`, and runs the Swift tests. | macOS, Xcode, XcodeGen, and the bundle built by `renderer` |

Without arguments it runs all four sections on macOS and the first three elsewhere, and then reports that `swift` did not run. It checks for missing tools before it starts.

| Exit status | Meaning |
|---|---|
| 0 | Every selected section passed. |
| 2 | Unknown section. |
| Other | A check failed or a tool is missing. |

## selftest.sh

Reports whether the Quick Look extension is registered, enabled, and rendering, and prints a block to paste into bug reports.

```sh
scripts/selftest.sh [--ci] [SAMPLE.md]
```

| Argument | Meaning |
|---|---|
| `--ci` | Headless mode. No GUI calls and no live render. An unregistered extension is reported as INFO, not as a failure. |
| `SAMPLE.md` | Markdown file to render in local mode. Without it, a sample with frontmatter, currency, math, a table, a list, and a Mermaid diagram is generated in a temporary folder. |
| `-h`, `--help` | Print usage and exit 0. |

| Environment variable | Default | Meaning |
|---|---|---|
| `MDPREVIEW_APP` | auto-discovered | Path to `MD Preview.app`. When set, only that bundle is checked. |
| `MDPREVIEW_SAMPLE` | generated sample | Markdown file to render. The `SAMPLE.md` argument overrides it. |
| `QLMANAGE_TIMEOUT` | `15` | Seconds before `qlmanage -p` is stopped. Stopping it is expected; the result is judged from its output. |

Without `MDPREVIEW_APP`, the script looks for the app in this order: `/Applications/MD Preview.app`, `~/Applications/MD Preview.app`, `apple/build/Build/Products/Release/MD Preview.app`, `apple/build/Build/Products/Debug/MD Preview.app`.

Checks:

| Check | Statuses |
|---|---|
| **App bundle** | Reported only when no bundle is found. WARN, or FAIL in `--ci` mode with `MDPREVIEW_APP` set. |
| **Embedded appex** | Reported only when the app has no `Contents/PlugIns/PreviewExtension.appex`. WARN, or FAIL in `--ci` mode with `MDPREVIEW_APP` set. |
| **Bundle manifest** | PASS when the extension's `web/manifest.json` is valid JSON with a name and version. Otherwise WARN, or FAIL in `--ci` mode with `MDPREVIEW_APP` set. |
| **Extension entitlements** | PASS when the extension's signature has `app-sandbox` and `network.client`. Otherwise WARN, or FAIL in `--ci` mode with `MDPREVIEW_APP` set. |
| **Duplicate MD Preview bundles** | WARN when other copies with the same bundle IDs exist (found with `mdfind`). INFO when `mdfind` is unavailable. |
| **Quick Look extension enumeration failed** | FAIL, reported when `pluginkit -mAvvv -p com.apple.quicklook.preview` exits non-zero. |
| **Extension registered** | PASS. When not registered: FAIL in local mode, INFO in `--ci` mode. FAIL when `pluginkit` is missing. |
| **Extension enabled** | PASS when `pluginkit` shows `+` for the extension, otherwise WARN. |
| **Markdown UTI conflicts** | WARN when another enabled extension, not from Apple, claims Markdown or a broad type (`public.plain-text`, `public.text`, `public.data`, `public.content`, `public.item`). FAIL when the extension list cannot be parsed. |
| **Live Quick Look render** | Runs `qlmanage -p` on the sample. PASS, WARN when `qlmanage` prints nothing or is missing, FAIL when it reports that no preview was generated. INFO (skipped) in `--ci` mode. |

| Exit status | Meaning |
|---|---|
| 0 | No check failed. WARN and INFO results are allowed. |
| 1 | At least one check failed. |
| 2 | Invalid command-line option. |

The report starts with `================ MD Preview Quick Look self-test (copy below for bug reports) ================` and lists the time, macOS version, mode, bundle IDs, app path, web bundle version and hash, overall result, each check, and any competing or duplicate bundles.

## dev-reset-quicklook.sh

Makes Quick Look pick up a rebuilt extension.

```sh
scripts/dev-reset-quicklook.sh
```

Runs, in order:

```sh
qlmanage -r
qlmanage -r cache
killall -KILL quicklookd
```

No arguments or environment variables. Failures of these commands are ignored, so it exits 0. It does not register, enable, sign, or install anything. The extension's enabled state is kept.

## dev-sign-install.sh

Builds the app, signs it ad hoc, and installs it to `/Applications` for local testing without a paid Apple Developer account. Ad-hoc builds cannot be distributed.

```sh
scripts/dev-sign-install.sh [CONFIGURATION]
```

| Argument | Default | Meaning |
|---|---|---|
| `CONFIGURATION` | `Debug` | Xcode build configuration, `Debug` or `Release`. |

| Environment variable | Meaning |
|---|---|
| `MDPREVIEW_FULL_APPEX_ENTITLEMENTS=1` | With `Debug`, sign the extension with the full debug entitlements instead of the local set. |

Extension entitlements used:

| Configuration | Variable | Entitlements file |
|---|---|---|
| `Debug` | not set | `PreviewExtension-local.entitlements`: no App Group and no broad read access |
| `Debug` | `1` | `PreviewExtension-debug.entitlements` |
| Any other value | ignored | `PreviewExtension-release.entitlements` |

Steps:

1. Removes stale copies. Unregisters the extension in `/Applications/MD Preview.app` (the app itself is replaced in step 6). Unregisters and deletes every `PreviewExtension.appex` under `apple/build`, and deletes every `MD Preview.app` under `apple/build`. Unregisters the extensions inside every `~/Library/Developer/Xcode/DerivedData/mdpreview-*` folder and deletes the folder.
2. Builds the web bundle (`npm run build` in `shared/`).
3. Runs `xcodegen generate` and `xcodebuild … build` with `CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO` into a temporary derived-data folder.
4. Signs ad hoc, inside out: nested libraries and frameworks, then the extension with its entitlements, then the app with `apple/App/mdpreview.entitlements`. No hardened runtime.
5. Verifies the signature and checks that the extension has the sandbox entitlement.
6. Replaces `/Applications/MD Preview.app` and deletes `/Applications/mdpreview.app`.
7. Registers the app with Launch Services (`lsregister -f`) and the extension with `pluginkit -a`.
8. Runs `dev-reset-quicklook.sh` and opens the app.

Without the App Group entitlement, settings changed in the app do not reach Quick Look. Requires Node.js, XcodeGen, and Xcode.

## embed-bundle.sh

Copies the built web bundle into the Quick Look extension. The extension target runs it as a post-build phase.

```sh
scripts/embed-bundle.sh [SRC_WEB_DIR] [DEST_WEB_DIR]
```

| Argument | Default |
|---|---|
| `SRC_WEB_DIR` | `shared/dist/web` |
| `DEST_WEB_DIR` | `$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/web` (set by Xcode) |

- Uses `rsync -a --delete`, excluding `*.map` and `.DS_Store`.
- Exits 1 when no destination is given and the Xcode variables are unset, when the source folder is missing, or when it has no `preview.html`.

## gen-contract.mjs

Generates the Swift side of the bridge contract. See [Renderer bridge contract](renderer-bridge-contract.md).

```sh
node scripts/gen-contract.mjs
```

| Input | Outputs |
|---|---|
| `shared/src/bridge/host-contract.ts` | `apple/Shared/BridgeContract.swift`, `apple/contract-fields.generated.json` |

- Reads `SCHEMA_VERSION` from the TypeScript file.
- Compares the field names of each TypeScript type and message with the field list of the Swift mirror. A difference stops the script before it writes anything.
- Prints `gen-contract: wrote <repository>/apple/Shared/BridgeContract.swift (schemaVersion=2)`, with the absolute path of the output file, then the number of types and messages verified and the absolute path of the field manifest.
- Exits 1 when `SCHEMA_VERSION` is missing, an interface is missing, or fields differ.
- `verify.sh contract` runs it, locally and in CI, and fails if `git diff` shows changes to either output file.

## embed-provisioning-profiles.sh

Validates the Developer ID provisioning profiles that authorize the App Group, and copies them into the app and the extension. Run it before `codesign.sh --config release`.

```sh
scripts/embed-provisioning-profiles.sh [APP_PATH]
```

| Argument or variable | Required | Default or meaning |
|---|---|---|
| `APP_PATH` (argument or variable) | no | `apple/build/mdpreview.xcarchive/Products/Applications/MD Preview.app` |
| `APP_PROVISIONING_PROFILE` | yes | Path to, or base64 of, the app's profile. |
| `APPEX_PROVISIONING_PROFILE` | yes | Path to, or base64 of, the extension's profile. |
| `TEAM_ID` | yes | Apple Developer Team ID. |
| `APP_BUNDLE_ID` | no | `com.openadviser.mdpreview` |
| `APPEX_BUNDLE_ID` | no | `com.openadviser.mdpreview.PreviewExtension` |
| `APP_GROUP_ID` | no | `group.com.openadviser.mdpreview` |

For each profile, the script checks that:

- the bundle's `CFBundleIdentifier` matches the expected ID,
- the profile is a valid signed profile,
- its `com.apple.application-identifier` is `<TEAM_ID>.<bundle ID>`,
- it allows the App Group,
- it has not expired.

It then writes `Contents/embedded.provisionprofile` in the app and in the extension.

## codesign.sh

Signs `MD Preview.app` with a Developer ID and the hardened runtime, inside out. With `--dmg`, it signs a disk image instead.

```sh
scripts/codesign.sh [--config debug|release] [APP_PATH]
scripts/codesign.sh --dmg DMG_PATH
```

| Argument | Default | Meaning |
|---|---|---|
| `--config` | `release` | Selects the extension entitlements file. `--config=VALUE` also works. |
| `APP_PATH` | `apple/build/Build/Products/Release/MD Preview.app`, or `…/Debug/…` for `debug` | App bundle to sign. The `APP_PATH` variable is also read. |
| `--dmg` | | Sign the disk image at `DMG_PATH` and exit. `--dmg=DMG_PATH` also works. See [Signing a disk image](#signing-a-disk-image). |
| `-h`, `--help` | | Print usage and exit 0. |

| Environment variable | Required | Meaning |
|---|---|---|
| `SIGNING_IDENTITY` | one of the identity options | Identity name or SHA-1 already in a keychain. `DEVELOPER_ID_APPLICATION` is used when this is unset. |
| `DEVELOPER_ID_CERT` | one of the identity options | Path to, or base64 of, a Developer ID Application `.p12`. It is imported into a temporary keychain that is deleted on exit. The identity is detected when `SIGNING_IDENTITY` is unset. |
| `DEVELOPER_ID_CERT_PASSWORD` | with `DEVELOPER_ID_CERT` | Password for the `.p12`. |
| `KEYCHAIN_PASSWORD` | no | Password for the temporary keychain. Random by default. |
| `TEAM_ID` | for `release` | 10-character Apple Developer Team ID, uppercase letters and digits. Optional with `--dmg`. |

Steps:

1. For `release`: requires `Contents/embedded.provisionprofile` in the app and the extension, and a valid `TEAM_ID`. Copies each entitlements file and adds `com.apple.application-identifier` = `<TEAM_ID>.<CFBundleIdentifier>` and `com.apple.developer.team-identifier` = `<TEAM_ID>`.
2. Signs nested code in `Contents/Frameworks`, `Contents/XPCServices`, `Contents/Library`, and `Contents/Helpers` of the app and the extension, deepest first, with `--options runtime --timestamp` and no entitlements.
3. Signs the extension with its entitlements (`PreviewExtension-release.entitlements` or `PreviewExtension-debug.entitlements`).
4. Signs the app with `apple/App/mdpreview.entitlements`.
5. Runs `codesign --verify --deep --strict` on the app and `codesign --verify --strict` on the extension.
6. For `release`: checks that each signed application identifier, team identifier, and App Group is allowed by that bundle's embedded profile, and that the profile's `DeveloperCertificates` list the certificate that signed the bundle. The certificates are compared by the SHA-256 of their DER bytes. The script fails when the signature carries no certificate (an ad-hoc signature), when the profile has no `DeveloperCertificates`, or when none of them matches. The fix for the last case is to regenerate the profiles for the current Developer ID certificate.
7. Prints a signature summary and runs `spctl --assess`. A rejection here is expected before notarization and does not fail the script.

### Signing a disk image

`scripts/codesign.sh --dmg DMG_PATH` uses the same identity variables as an app signing run (`SIGNING_IDENTITY`, or `DEVELOPER_ID_CERT` and `DEVELOPER_ID_CERT_PASSWORD`, and `KEYCHAIN_PASSWORD`). It:

1. Exits 1 if `DMG_PATH` is not a file.
2. Signs the image with `codesign --force --timestamp --sign`. A disk image gets no hardened runtime and no entitlements.
3. Runs `codesign --verify --strict` on the image.
4. When `TEAM_ID` is set, checks that the signature's `TeamIdentifier` equals it.

Run it after `make-dmg.sh` and before `notarize.sh` on the disk image. Gatekeeper assesses the disk image's own signature, which the signed app inside it does not provide.

## notarize.sh

Submits a signed `.app` or `.dmg` to Apple's notary service, staples the ticket, and verifies it.

```sh
scripts/notarize.sh ARTIFACT_PATH
```

`ARTIFACT_PATH` can also come from the `ARTIFACT_PATH` or `DMG_PATH` variable. The path must end in `.app` or `.dmg`.

| Environment variable | Meaning |
|---|---|
| `ASC_KEYCHAIN_PROFILE` | Name of a `xcrun notarytool store-credentials` profile. Used when set. |
| `ASC_KEY_ID` | App Store Connect API key ID. Letters and digits only when `ASC_KEY` holds the key contents. |
| `ASC_ISSUER_ID` | App Store Connect issuer ID. |
| `ASC_KEY` | Path to, or PEM contents of, the `AuthKey_*.p8` key. |

Set either `ASC_KEYCHAIN_PROFILE`, or all three of `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_KEY`.

| Artifact | Steps |
|---|---|
| `.app` | Zip with `ditto`, submit with `notarytool submit --wait --timeout 30m`, `stapler staple`, then verify with `codesign --verify --strict`, `spctl --assess --type exec`, and `stapler validate`. |
| `.dmg` | Check the image's signature with `codesign --verify --strict` and exit 1 if it is unsigned or invalid, before anything is submitted. Then submit, staple, `stapler validate`, `spctl --assess --type open --context context:primary-signature`, `codesign --verify --strict`, and mount the image and verify the app inside like an `.app`. |

When notarization fails, the script prints the notary log for the submission and exits 1. If `notarytool` returned no submission ID, for example because the credentials were rejected, it prints `notarytool did not return a submission id; the upload was not accepted.` instead of the log. The captured `notarytool` output is removed on every exit path.

## make-dmg.sh

Packages a signed, notarized, and stapled app into a compressed disk image with a link to `/Applications`. The image is not signed, so a local image needs no signing identity. For a release, sign it with [`codesign.sh --dmg`](#signing-a-disk-image), then notarize it. `notarize.sh` refuses an unsigned image.

```sh
scripts/make-dmg.sh [APP_PATH] [DMG_PATH]
```

| Argument or variable | Default |
|---|---|
| `APP_PATH` | `apple/build/Build/Products/Release/MD Preview.app` |
| `DMG_PATH` | `apple/build/mdpreview-<version>.dmg` |
| `VOLUME_NAME` | `mdpreview <version>` |

- `<version>` is the app's `CFBundleShortVersionString`, or `0.0.0` if it cannot be read.
- Uses `create-dmg` when it is installed, otherwise `hdiutil create` with format `UDZO` and file system `HFS+`.
- A non-zero exit from `create-dmg` is ignored if the image exists.
- Runs `hdiutil verify` on the result and exits 1 if it fails.

## make-appcast.sh

Writes a Sparkle appcast with an EdDSA signature for a disk image. In-app updates are not part of the current release; the release workflow runs this script only when the repository variable `ENABLE_SPARKLE_APPCAST` is `true`, the build is notarized, and `SPARKLE_PRIVATE_KEY` is set.

```sh
scripts/make-appcast.sh DMG_PATH
```

| Environment variable | Required | Default or meaning |
|---|---|---|
| `SPARKLE_PRIVATE_KEY` | yes | Base64 Ed25519 private key. Written to a temporary file with mode 600 and removed on exit. `sign_update` receives only that file's path, never the key itself as an argument. |
| `VERSION` | no | Taken from a file name of the form `mdpreview-<version>.dmg`. |
| `APPCAST_OUTPUT` | no | `apple/build/appcast.xml` |
| `APPCAST_DOWNLOAD_BASE` | no | Base URL for the download link. Without it, `GITHUB_REPOSITORY` is required and the link points to the GitHub release asset for tag `v<version>`. |
| `APPCAST_CHANNEL_TITLE` | no | `mdpreview` |
| `MIN_SYSTEM_VERSION` | no | `13.0` |
| `SPARKLE_BIN` | no | Folder that contains Sparkle's `sign_update`. Otherwise `PATH` and common install locations are searched. |
| `APPCAST_RELEASE_NOTES_URL` | no | Adds a `sparkle:releaseNotesLink` element. |

The script passes the key file to `sign_update` with `-f` when the tool's help lists that option, otherwise with `--ed-key-file`. A `sign_update` that supports neither is refused, and the script exits with an error instead of passing the key on the command line. Use a Sparkle release whose `sign_update` supports `-f`.

The script generates the appcast file only. It does not publish it.

## Renderer package scripts

Run these in `shared/`. The package requires Node.js 22.12 or later; the repository's `.nvmrc` names the version.

| Command | Action |
|---|---|
| `npm ci` | Install dependencies from `package-lock.json`. |
| `npm run build` | Run `licenses`, then `vendor`, then build the bundles with esbuild into `shared/dist/web`. |
| `npm run licenses` | Regenerate `shared/THIRD_PARTY_LICENSES.txt`. Fails when a package in the runtime closure has no license file. |
| `npm run check:licenses` | Check that `THIRD_PARTY_LICENSES.txt` is current, without writing it. |
| `npm run vendor` | Copy the KaTeX stylesheet and fonts into `shared/themes` and Mermaid into `shared/assets`. |
| `npm run typecheck` | `tsc --noEmit` |
| `npm test` | Run the unit tests once with Vitest. |
| `npm run test:watch` | Run Vitest in watch mode. |
| `npm run dev` | Build, then serve a test page at `http://localhost:4173/__dev_harness.html`. Set `PORT` to use another port. |

`shared/dist/web` contains `preview.html`, `viewer.bundle.js`, `renderer.bundle.js`, `generator.bundle.js`, `themes/`, `assets/`, `manifest.json`, `LICENSE.txt`, `NOTICE.txt`, and `THIRD_PARTY_LICENSES.txt`.
