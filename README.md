<p align="center">
  <img src="apple/App/Assets.xcassets/AppIcon.appiconset/AppIcon-256.png" width="128" height="128" alt="MD Preview icon">
</p>

# MD Preview

[![CI](https://github.com/openadviser/mdpreview/actions/workflows/ci.yml/badge.svg)](https://github.com/openadviser/mdpreview/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000.svg?logo=apple)](INSTALL.md)

MD Preview is a native, offline Markdown Quick Look extension and editor for
macOS. Select a Markdown file in Finder and press Space for a rendered preview,
or open the file in MD Preview to edit and export it.

## Highlights

- **Native Quick Look integration** for `.md`, `.markdown`, and related extensions.
- **CommonMark, GFM, and Obsidian basics**, including tables, task lists,
  callouts, highlights, wiki links, and embeds.
- **Offline math and diagrams** with KaTeX and Mermaid; no CDN dependency.
- **Rendered and source surfaces** in both Quick Look and the companion app.
- **In-place block editing and raw-source editing** in the app, with autosave,
  Save (⌘S), Duplicate, Revert To Saved, undo, and external-change detection.
- **HTML, PDF, DOCX, and ODT export** with documented fidelity limits.
- **Themes and custom CSS**, persisted through an App Group shared with the
  Quick Look extension.
- **Privacy by design**: no telemetry, no analytics, and network access is
  blocked in the preview web view.

## Requirements

- macOS 13 Ventura or later
- Apple Silicon or Intel

## Install

**Source only for now.** [Build from source](#build-from-source) to try MD
Preview today. The first notarized disk image will appear on
[GitHub Releases](https://github.com/openadviser/mdpreview/releases).
The [Homebrew tap](https://github.com/openadviser/homebrew-mdpreview) does not
yet contain an installable cask.

After installation, launch MD Preview once and enable it in **System Settings →
General → Login Items & Extensions → Quick Look** (macOS 15 and later) or
**System Settings → Privacy & Security → Extensions → Quick Look** (macOS 13 and
14). See [INSTALL.md](INSTALL.md)
for the complete setup and troubleshooting guide.

## Build from source

Install Node.js 22.12+ (see `.nvmrc`), Xcode, and XcodeGen:

```sh
brew install xcodegen
git clone https://github.com/openadviser/mdpreview.git
cd mdpreview

cd shared
npm ci
npm run build
npm test

cd ../apple
xcodegen generate
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview \
  -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build test
cd ..
```

The unsigned build and tests need no Apple account. Loading the Quick Look
extension in Finder requires signing. Read the [local installation
guide](docs/how-to/sign-and-install-a-local-build.md) first: the smoke-test
script replaces `/Applications/MD Preview.app` and uses reduced entitlements.

## Documentation

The full documentation is in [docs/](docs/README.md), organized into four kinds
of pages:

- [Tutorials](docs/tutorials/README.md): guided first steps, starting with
  [Getting started](docs/tutorials/getting-started.md).
- [How-to guides](docs/how-to/README.md): steps for specific tasks, such as
  troubleshooting Quick Look, exporting, or building from source.
- [Reference](docs/reference/README.md): settings, Markdown syntax, shortcuts,
  file types, limits, and scripts.
- [Explanation](docs/explanation/README.md): architecture, the rendering
  pipeline, the editing model, security, and design decisions.

## Architecture

MD Preview has two layers:

- `shared/` is the portable TypeScript renderer. It produces a static, offline
  web bundle from markdown-it, KaTeX, Mermaid, and highlight.js.
- `apple/` contains the Swift companion app, Quick Look extension, shared bridge,
  and native tests. Its Xcode project is generated from `apple/project.yml`.

The Quick Look extension is sandboxed and treats Markdown as untrusted input.
It loads the renderer into a hardened `WKWebView`, restricts navigation and
networking, and resolves local assets through a scoped custom URL handler. Read
[docs/explanation/architecture.md](docs/explanation/architecture.md) for the
component and trust-boundary overview.

## Repository layout

| Path | Purpose |
|---|---|
| `shared/` | Portable renderer, themes, browser harness, and TypeScript tests |
| `apple/` | macOS app, Quick Look extension, XcodeGen manifest, and Swift tests |
| `scripts/` | Build, signing, notarization, packaging, and self-test tools |
| `docs/` | User and contributor documentation (tutorials, how-to guides, reference, explanation) |
| `homebrew/` | Reference Homebrew cask used to bootstrap the external tap |

## Development and testing

- [CONTRIBUTING.md](CONTRIBUTING.md) — setup, conventions, and pull requests
- [TESTING.md](TESTING.md) — renderer, browser, Swift, Finder, and QA levels
- [SECURITY.md](SECURITY.md) — security model and private reporting process
- [PRIVACY.md](PRIVACY.md) — local data and network behavior
- [SUPPORT.md](SUPPORT.md) — where to ask questions and report problems
- [CHANGELOG.md](CHANGELOG.md) — user-facing release history

[CI](docs/how-to/run-the-tests.md#know-what-ci-runs) checks the renderer and
bridge contract on Linux and builds and tests the native app on macOS 15 and
26. It runs on pull requests and pushes to `main`. Real Finder and Quick Look
rendering requires a logged-in GUI session
and is covered by the manual QA checklist.

## Contributing

Bug reports, documentation improvements, tests, and focused pull requests are
welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) and the
[Code of Conduct](CODE_OF_CONDUCT.md) first. Security issues must follow the
private process in [SECURITY.md](SECURITY.md).

## License

MD Preview is licensed under the [Apache License 2.0](LICENSE); see the project
[NOTICE](NOTICE) as well. Third-party licenses are documented in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and the generated
[`shared/THIRD_PARTY_LICENSES.txt`](shared/THIRD_PARTY_LICENSES.txt).
