# MD Preview documentation

MD Preview is a macOS Quick Look extension and companion app for Markdown. It
works offline. These pages cover using it, building it, and how it works.

The documentation follows the [Diátaxis](https://diataxis.fr) framework. Each
page has one job. Pick the kind of page that matches what you need right now.

|  | **When you are learning** | **When you are working** |
|---|---|---|
| **Practical steps** | [Tutorials](tutorials/README.md): guided lessons for new users, with a known result at the end. | [How-to guides](how-to/README.md): steps for a specific task, for readers who know the basics. |
| **Background and facts** | [Explanation](explanation/README.md): how the parts fit together and why they were built that way. | [Reference](reference/README.md): exact settings, syntax, limits, file types, scripts, and contracts. |

New to MD Preview? Start with
[Getting started with MD Preview](tutorials/getting-started.md).

## Tutorials

- [Getting started with MD Preview](tutorials/getting-started.md): install
  the app, turn on the Quick Look extension, preview a file with **Space**,
  switch between rendered and source views, and open the file in the app.
- [Edit and export your first document](tutorials/edit-and-export-your-first-document.md):
  edit a block in place, edit the raw Markdown, undo a change, see how the app
  saves, and export to PDF and HTML.

## How-to guides

Install and set up:

- [Install MD Preview and enable Quick Look](how-to/install-and-enable-quick-look.md):
  install with Homebrew or the disk image, turn on the extension, and update.
- [Troubleshoot Quick Look](how-to/troubleshoot-quick-look.md): fix missing,
  stale, or plain-text previews.
- [Uninstall MD Preview](how-to/uninstall.md): remove the app, the extension,
  and optionally its settings and caches.

Write and view documents:

- [Edit a document](how-to/edit-a-document.md): switch to editing, edit a
  block or the whole source, undo, and save files in their original encoding.
- [Customize the appearance of previews](how-to/customize-appearance.md):
  choose a theme, add custom CSS, set how frontmatter appears, and choose
  whether files open rendered or as source.
- [Write math and diagrams](how-to/write-math-and-diagrams.md): use KaTeX math
  and Mermaid diagrams.
- [Use Obsidian syntax](how-to/use-obsidian-syntax.md): write callouts,
  highlights, wikilinks, embeds, and tags.
- [Include images and local files](how-to/include-images-and-local-files.md):
  reference images so they load in previews and exports.
- [Export a document](how-to/export-a-document.md): export to HTML, PDF, Word,
  or OpenDocument.

Develop and release:

- [Build MD Preview from source](how-to/build-from-source.md): build the
  renderer and the unsigned app.
- [Run the tests](how-to/run-the-tests.md): run the renderer, Swift, and Quick
  Look checks.
- [Sign and install a local build](how-to/sign-and-install-a-local-build.md):
  ad-hoc sign your build to test it in Finder.
- [Release a new version](how-to/release-a-new-version.md): tag and publish a
  signed, notarized release (maintainers).

## Reference

- [Markdown syntax](reference/markdown-syntax.md): every supported syntax
  element, grouped by feature setting.
- [Settings](reference/settings.md): every setting, its default, and its
  stored key.
- [Menus and keyboard shortcuts](reference/menus-and-keyboard-shortcuts.md):
  app menu commands, window controls, editor keys, and Quick Look toolbar
  buttons.
- [Supported file types](reference/supported-file-types.md): file extensions,
  type identifiers, text encodings, line endings, and image formats.
- [Export formats](reference/export-formats.md): what each export format
  includes, changes, and leaves out.
- [Limits and security controls](reference/limits-and-security-controls.md):
  size caps, timeouts, Content Security Policy, network rules, and
  entitlements.
- [Scripts](reference/scripts.md): every tool in `scripts/` and the renderer's
  npm scripts.
- [Renderer bridge contract](reference/renderer-bridge-contract.md): the JSON
  contract between the native hosts and the web renderer.
- [Quick Look QA checklist](reference/quick-look-qa-checklist.md): manual
  release checks for Quick Look, the app, editing, and export.

## Explanation

- [Architecture](explanation/architecture.md): how the renderer, the Quick
  Look extension, and the app fit together.
- [Rendering pipeline](explanation/rendering-pipeline.md): each step from
  Markdown text to the rendered page.
- [Editing model](explanation/editing-model.md): block editing, raw source
  editing, undo, saving, text encodings, and external changes.
- [Security and privacy model](explanation/security-and-privacy-model.md): why
  documents are treated as untrusted, and how previews stay offline and
  confined.
- [Design decisions](explanation/design-decisions.md): the main choices, their
  trade-offs, and known limitations.

## Project files

These files live at the root of the repository:

- [README](../README.md): project overview.
- [INSTALL](../INSTALL.md): installation and setup in one page.
- [CONTRIBUTING](../CONTRIBUTING.md): development setup, conventions, and pull
  requests.
- [TESTING](../TESTING.md): test levels from renderer unit tests to Quick Look
  in Finder.
- [SECURITY](../SECURITY.md): security model and private vulnerability
  reporting.
- [PRIVACY](../PRIVACY.md): what data stays local and how the network is
  handled.
- [SUPPORT](../SUPPORT.md): where to ask questions and report problems.
- [CHANGELOG](../CHANGELOG.md): release history.
- [CODE_OF_CONDUCT](../CODE_OF_CONDUCT.md): expected behavior in project
  spaces.
- [GOVERNANCE](../GOVERNANCE.md): how the project is run and how decisions
  are made.
- [THIRD_PARTY_NOTICES](../THIRD_PARTY_NOTICES.md): licenses of bundled
  third-party components.
