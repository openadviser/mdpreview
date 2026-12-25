# Contributing to MD Preview

Thank you for helping improve MD Preview. Contributions of code, tests,
documentation, bug reports, and reproducible compatibility findings are welcome.

By participating, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
For security vulnerabilities, do not open a public issue; follow
[SECURITY.md](SECURITY.md).

## Before opening a pull request

1. Search existing issues and pull requests.
2. Open an issue before large features, architecture changes, new dependencies,
   entitlement changes, or changes to the Swift–JavaScript bridge.
3. Keep pull requests focused. Unrelated cleanup should be separate.
4. Add or update tests for behavior changes.

Small bug fixes and documentation corrections do not need a prior issue.

## Prerequisites

- Node.js 22.12 or later (see `.nvmrc`) and npm
- macOS 13 or later for native development
- Xcode
- XcodeGen (`brew install xcodegen`)

The renderer can be developed and tested on any Node-supported platform. Native
app and Quick Look work requires macOS.

## Repository structure

| Path | Purpose |
|---|---|
| `shared/` | Portable TypeScript renderer and browser harness |
| `apple/App/` | Companion app, settings, editor, and export UI |
| `apple/PreviewExtension/` | Sandboxed Quick Look extension |
| `apple/Shared/` | Swift code shared by the app and extension |
| `apple/Tests/` | Native contract and behavior tests |
| `scripts/` | Build, signing, packaging, and diagnostic tools |

See [docs/explanation/architecture.md](docs/explanation/architecture.md) for the
data flow and trust boundaries. The full documentation index is
[docs/README.md](docs/README.md).

## Verify your change

Commit your work, then run the script that the CI jobs call:

```sh
scripts/verify.sh
```

It needs [ShellCheck](https://www.shellcheck.net) in addition to the
prerequisites above. Outside macOS it skips the Swift checks, which the macOS CI
jobs run on your pull request. The sections below show the individual steps.

## Renderer workflow

```sh
cd shared
npm ci
npm run typecheck
npm test
npm run build
npm run check:licenses
cd ..
```

From `shared/`, use `npm run dev` to open the browser harness at
`http://localhost:4173/__dev_harness.html`.

## Native workflow

Build the shared bundle first, then generate the Xcode project:

```sh
cd apple
xcodegen generate
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview \
  -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview \
  -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test
cd ..
```

Do not edit `apple/mdpreview.xcodeproj` directly. It is generated and ignored;
make project changes in `apple/project.yml`.

Unsigned builds compile and test without Apple credentials, but macOS will not
load an unsigned Quick Look extension. From the repository root,
`scripts/dev-sign-install.sh Debug` creates an ad-hoc smoke-test build. It
clears the local build products and replaces `/Applications/MD Preview.app`.
Read the [local signing guide](docs/how-to/sign-and-install-a-local-build.md)
for the limitations on shared settings and relative files.

## Architecture constraints

- Keep `shared/` platform-independent.
- The Quick Look extension must remain sandboxed and extension-safe; it may not
  use app-only APIs such as `NSApp` or `NSWorkspace`.
- Treat Markdown, frontmatter, links, diagram source, and sibling assets as
  untrusted input.
- Do not weaken CSP, navigation policy, asset scoping, input caps, or export
  validation without a security-focused design review and regression tests.
- Generate bridge mirrors with `node scripts/gen-contract.mjs`; never hand-edit
  generated contract files independently.
- Prefer maintained, widely adopted dependencies with compatible licenses.

## Tests and commits

- Add renderer tests under `shared/test/` and Swift tests under `apple/Tests/`.
- Reproduce bugs with a failing test when practical.
- Use clear, imperative commit subjects.
- Keep generated files, the lockfile, and third-party notices synchronized.
- Do not commit credentials, provisioning profiles, certificates, local build
  products, `.env` files, or generated Xcode projects.

The full test matrix and manual Finder coverage are documented in
[TESTING.md](TESTING.md).

## Pull request checklist

- [ ] The change is focused and explained.
- [ ] Relevant tests were added or updated.
- [ ] `scripts/verify.sh` and applicable Swift tests pass.
- [ ] Generated bridge and license artifacts are current.
- [ ] User-facing or contributor documentation is updated.
- [ ] No secrets, private paths, signing material, or unrelated build artifacts
      are included.

## Licensing of contributions

Unless you explicitly state otherwise, contributions intentionally submitted to
this project are provided under the [Apache License 2.0](LICENSE), including its
copyright and patent terms. You must have the right to submit the contribution.

Release signing and publication are maintainer-only operations documented in
[docs/how-to/release-a-new-version.md](docs/how-to/release-a-new-version.md).
