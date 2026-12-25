# Run the tests

This guide runs the same checks that continuous integration runs, plus the
manual Quick Look checks that need a real Mac desktop. Run the parts that match
what you changed.

It assumes you have cloned the repository and installed the tools listed in
[Build MD Preview from source](build-from-source.md).

## Run everything

Commit your work, then from the repository root:

```sh
scripts/verify.sh
```

The CI jobs call this script. It needs Node.js and
[ShellCheck](https://www.shellcheck.net), plus Xcode and XcodeGen on macOS, and
stops at the first failure. On other systems it skips the Swift build and tests
and says so. To run one part, name it:

| Section | Checks |
|---|---|
| `contract` | Drift of the generated Swift bridge mirror |
| `shell` | ShellCheck warnings and errors in `scripts/*.sh` |
| `renderer` | Clean install, dependency audit, licenses, typecheck, tests, build, built-bundle test, drift of vendored files |
| `swift` | Xcode project generation, app build, Swift tests (macOS only, after `renderer`) |

It does not run the [headless extension check](#run-the-headless-extension-check),
which registers the build with macOS. The sections below run single checks.

## Run the renderer tests

The renderer tests run in Node.js and need no Xcode or macOS:

```sh
cd shared
npm ci
npm test
npm run typecheck
```

`npm test` runs every test under `shared/test/` with Vitest. To run one file:

```sh
npx vitest run test/unit/math.test.ts
```

To rerun tests as you edit:

```sh
npm run test:watch
```

## Test the built bundle

`test/build/dist-smoke.test.ts` checks the files in `shared/dist/web`. It is
skipped when no build exists. To make a missing build fail the test, as CI
does:

```sh
npm run build
MDPREVIEW_REQUIRE_DIST=1 npx vitest run test/build/dist-smoke.test.ts
```

## Check licenses and dependencies

```sh
npm run check:licenses
npm audit --audit-level=high
```

`check:licenses` fails when the bundled third-party license file is out of date.
Run `npm run build` to regenerate it, then commit the result.

## Check for drift in generated files

CI fails when committed generated files do not match what the build produces.
From the repository root, after `npm run build` in `shared/`:

```sh
git status --porcelain -- shared/assets shared/themes shared/THIRD_PARTY_LICENSES.txt
```

Any output means the vendored assets or license file are stale. Commit the
rebuilt files.

If you changed `shared/src/bridge/host-contract.ts`, regenerate the Swift
mirror, commit it, and check that it is current:

```sh
node scripts/gen-contract.mjs
git commit apple/Shared/BridgeContract.swift apple/contract-fields.generated.json
scripts/verify.sh contract
```

See the [renderer bridge contract](../reference/renderer-bridge-contract.md).

## Run the Swift tests

Build the renderer first (`npm run build` in `shared/`), because the app build
embeds it. Then, from `apple/`:

```sh
xcodegen generate
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview \
  -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test
```

This runs the `ContractTests` target, which holds every Swift test class in
`apple/Tests/`. To run one class, add `-only-testing`:

```sh
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview \
  -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  -only-testing:ContractTests/AssetResolverTests test
```

Some tests skip themselves when they cannot run without a desktop session, for
example `PDFExportSmokeTests` and parts of `RichTextExportTests`. On CI those
paths are covered by manual QA.

## Lint the shell scripts

```sh
shellcheck scripts/*.sh
```

## Run the headless extension check

CI ad-hoc signs the built extension, registers it, and runs the self-test in
`--ci` mode, which makes no GUI calls. To do the same after a Debug build, from
the repository root:

```sh
APP="apple/build/Build/Products/Debug/MD Preview.app"
codesign --force --sign - \
  --entitlements apple/PreviewExtension/PreviewExtension-local.entitlements \
  "$APP/Contents/PlugIns/PreviewExtension.appex"
pluginkit -a "$APP/Contents/PlugIns/PreviewExtension.appex"
MDPREVIEW_APP="$APP" scripts/selftest.sh --ci
```

With `MDPREVIEW_APP` set, `--ci` fails if the app, the embedded extension, or
its `manifest.json` is missing. An unregistered extension is reported as
information only.

`pluginkit -a` registers the build product with macOS. A registered copy in
`apple/build` can take over Quick Look from an installed copy with the same
bundle ID. When you finish, unregister it:

```sh
pluginkit -r "$APP/Contents/PlugIns/PreviewExtension.appex"
```

## Test Quick Look on your Mac

Automated tests cannot open Finder's Quick Look panel. To test real previews:

1. Sign and install the build with `scripts/dev-sign-install.sh Debug`. See
   [Sign and install a local build](sign-and-install-a-local-build.md).
2. Run the local self-test, which also renders a sample with `qlmanage -p`:

   ```sh
   scripts/selftest.sh
   ```

3. Select a Markdown file in Finder and press Space.

This ad-hoc build is for local smoke testing only. Release sign-off needs a
Developer ID–signed build; see
[Build under test](../reference/quick-look-qa-checklist.md#build-under-test) in
the Quick Look QA checklist, then walk the full checklist on each supported
macOS version.

## Know what CI runs

| Job | Runs on | Checks |
|---|---|---|
| Bridge contract | `ubuntu-24.04` | Regenerate the Swift mirror and field manifest and check for drift |
| Shared core (JS/TS) | `ubuntu-24.04` | ShellCheck, `npm ci`, `npm audit --audit-level=high`, `check:licenses`, `typecheck`, `npm test`, `npm run build`, the built-bundle test, vendored asset drift |
| macOS build & test | `macos-15` and `macos-26` | Renderer build, XcodeGen, unsigned app build, Swift tests, headless extension check |

The jobs call `scripts/verify.sh`; the macOS jobs add the headless extension
check. All jobs use GitHub-hosted runners and run on pull requests and pushes to
`main`. Maintainers can also run the suite from **Actions → CI → Run workflow**
or with `gh workflow run ci.yml --ref main`. No release secrets are needed.

## Related

- [TESTING.md](../../TESTING.md)
- [Scripts reference](../reference/scripts.md)
- [Quick Look QA checklist](../reference/quick-look-qa-checklist.md)
