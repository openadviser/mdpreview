# Design decisions

This page explains the main choices behind MD Preview, what each one costs, and
what is knowingly left out. For how the pieces fit together, read
[Architecture](architecture.md) first.

## A Quick Look extension plus a companion app

The first job is previewing: select a Markdown file in Finder, press Space, and
see it rendered. macOS only offers that through a Quick Look preview extension,
and an extension has to ship inside an app. MD Preview uses that app for the
work an extension cannot do well:

- **Settings.** The extension has no user interface of its own beyond the
  preview, so themes, Markdown features and the Self-Test live in the app.
- **Editing and export.** The extension is sandboxed with read-only access and
  sometimes previews a temporary copy. Writing files belongs in a normal
  document app with autosave, undo and save panels.
- **Diagnosis.** Whether a Quick Look extension is enabled, and whether another
  extension claims the same file types, is invisible from inside the extension.
  The app's Self-Test can check both.

The app registers as an **Alternate** editor for Markdown. It appears in
**Open With** but never takes over double-clicking `.md` files. The Markdown
type is imported, not exported, and plain `.txt` files are not claimed, so
installing MD Preview does not change how other apps treat your files.

## Offline first

Everything the renderer needs ships in the app: markdown-it and its plugins,
KaTeX with its fonts, Mermaid, highlight.js and the themes. Nothing is loaded
from a CDN, and the preview's web view blocks network requests entirely.

This was chosen for three reasons:

- **Privacy.** A preview that can make requests can tell someone that a file
  was opened. A preview that cannot make requests cannot.
- **Reliability.** Previews work on a plane, behind a proxy, and years from now
  when a CDN URL has changed.
- **Security.** With no network, a whole class of document-driven attacks has
  nowhere to send data.

The cost is that remote images in a document are not shown, and that updating
KaTeX or Mermaid means shipping a new release. See
[Security and privacy model](security-and-privacy-model.md) for how the block
is enforced.

## Developer ID and notarization, not the Mac App Store

MD Preview is distributed as a notarized DMG on GitHub Releases and through a
Homebrew cask that installs from the same DMG. The app inside is signed with a
Developer ID certificate. The DMG is signed with the same certificate, then
notarized and stapled. MD Preview is not in the Mac App Store.

The current design does not fit the Mac App Store's rules:

- the companion app is not sandboxed, and the Mac App Store requires apps to
  be sandboxed;
- the Quick Look extension uses a read-only temporary-exception entitlement so
  it can show images next to the previewed file.

Developer ID with notarization still gives Gatekeeper verification of every
build. The app and the DMG are both notarized and stapled, so the app also
verifies when Homebrew copies it out of the DMG. The DMG needs its own
signature as well: Gatekeeper assesses a disk image by the image's own
signature, which the signed app inside it does not provide. The release
scripts therefore refuse to notarize an unsigned DMG.

Updates come from Homebrew (`brew upgrade --cask mdpreview`) or a new DMG. The
cask sets `auto_updates false`, so Homebrew owns version management. There is
no in-app updater.

## A portable renderer core

The renderer is TypeScript with no dependency on AppKit, Quick Look or
entitlements. Its core is a pure function: Markdown in, HTML strings out, with
no DOM and no network.

This buys several things:

- **Testability.** The renderer is tested in Node with vitest, without a Mac,
  a web view or a signed build.
- **One renderer for every host.** Quick Look, the document window, the
  settings preview and the headless Word/OpenDocument exporter all run the same
  code, so a document renders the same everywhere.
- **A narrow native boundary.** Swift handles only what needs the OS: file
  access, sandboxing, windows, documents and signing. The boundary is one typed
  bridge contract, generated from TypeScript into Swift and checked in CI.

The cost is a two-language codebase and a generated contract that must be kept
in step. The [Renderer bridge contract](../reference/renderer-bridge-contract.md)
reference describes that boundary.

## Rendering in a web view

Rendering to native text (`NSAttributedString`) would avoid a web view, but
KaTeX output, Mermaid diagrams, syntax-highlighted code and CSS themes all need
a browser engine to look right. So both Quick Look and the app render in a
`WKWebView`, hardened as described in the security model.

The web view also isolates JavaScript in WebKit's separate web-content
process. The code contains a second path that pre-renders in JavaScriptCore
inside the Quick Look extension, but it is disabled. A runaway script in an
in-process JavaScript context cannot be interrupted, and a previewer must never
be held hostage by a crafted document. Running that path again would need a
separate helper process that can be stopped.

## markdown-it

The renderer is built on markdown-it for these reasons:

- **CommonMark parsing in pure JavaScript.** It runs the same in a web view,
  in JavaScriptCore and in Node.
- **A plugin model.** GFM extras, Obsidian syntax and math are each a set of
  plugins. A feature group is a list of plugins, not a fork of the parser.
- **Token line maps.** markdown-it records the source lines of each block. The
  renderer turns those into the line ranges that make block editing possible,
  without a second parser.
- **Raw HTML can be switched off.** With `html: false`, HTML in a document is
  escaped instead of interpreted.

## Raw HTML is shown as text

Many Markdown tools pass raw HTML through, sometimes after sanitizing it. MD
Preview escapes it. A previewer that renders untrusted files gains little from
raw HTML and would carry a lot of risk, and a sanitizer is one more component
that has to be right every time. The cost is that documents that rely on inline
HTML (for example `<details>` or `<kbd>`) show the tags as text.

## One superset of flavors by default

Markdown files come from many places: GitHub READMEs, Obsidian vaults,
technical notes with math. Instead of asking you which dialect a file uses, MD
Preview turns everything on by default: the default preset,
**Smart Superset (CommonMark + GFM + Obsidian)**, enables GFM extras and
Obsidian syntax, and the math and diagram toggles are on by default too.

This works because the extensions are mostly additive and the rules that could
misfire are guarded:

- `$` is not treated as math when it looks like currency (`$5`, `$10`), when it
  is escaped, or when it is followed by a space;
- `#` starts a tag only after whitespace or opening punctuation and only when
  the name contains a letter, so URL fragments, numbers like `#42` and colours
  like `#fff` are left alone;
- Obsidian comments are removed before any other inline rule runs.

Presets are a shortcut for the feature toggles. Choosing a preset sets the GFM
and Obsidian toggles and leaves math and diagrams as they were. The renderer
itself only reads the four toggles. Turning GFM off, which **CommonMark Strict**
does, removes all GFM syntax: tables, strikethrough, bare-URL links, task lists,
footnotes and definition lists. Math, diagrams and the YAML frontmatter
Properties table have their own settings, so they still render after
**CommonMark Strict** unless you turn them off too. See
[Settings](../reference/settings.md) for the full list.

## Settings in one shared file

The app writes settings to one JSON file in the App Group container, and the
extension reads it on every preview. Changes therefore apply to the next preview
without restarting anything, and the extension never has to write settings.
The last surface you chose in Quick Look is not part of that file; the
extension keeps it in its own local defaults.

## Known limitations

Version 1.0.0 has these known limitations. Most follow directly from the
decisions above:

- **Raw HTML is shown as text**, because the renderer escapes it instead of
  sanitizing it (see [Raw HTML is shown as text](#raw-html-is-shown-as-text)).
- **Remote images are not loaded**, because the preview has no network access
  (see [Offline first](#offline-first)).
- **Quick Look is read-only**, because the extension is sandboxed with
  read-only access and sometimes previews a temporary copy. Editing happens in
  the app (see [Editing model](editing-model.md)).
- **Local images must stay inside the document's folder or its Obsidian
  vault.** Paths are resolved from the note's folder, and inside a vault from
  the vault root as a fallback; MD Preview does not search the vault for a file
  name the way Obsidian does. The asset resolver serves files from one scope so
  that a document cannot read arbitrary files (see
  [Security and privacy model](security-and-privacy-model.md#layer-3-local-files-go-through-one-gate)).
- **Word and OpenDocument export are best effort.** They render a separate,
  plain version of the document and convert it with the macOS HTML importer
  instead of a browser engine, so math, diagrams and code highlighting do not
  carry over as they look in the preview.
- **There is no dedicated conflict dialog for files changed by another app.**
  The app relies on the standard macOS document behaviour (see
  [Changes made by other apps](editing-model.md#changes-made-by-other-apps)).
- **Block editing above 256,000 bytes has no visible notice.** Clicking a block
  opens nothing, and only VoiceOver announces that the document is too large;
  the source editor still works.

Exact caps, unsupported syntax and per-format export losses are listed in
[Limits and security controls](../reference/limits-and-security-controls.md),
[Markdown syntax](../reference/markdown-syntax.md) and
[Export formats](../reference/export-formats.md).

## Deferred work

The code and packaging already mark a few things as not done yet:

- **In-app updates.** The release workflow contains an update-feed step for
  Sparkle, switched off. Updates come through Homebrew or a new DMG for now.
- **Pre-rendering outside the web view.** The JavaScriptCore pre-render path
  stays disabled until it can run in a separate process that can be stopped.
- **Conflict handling for external edits.** The document class has a hook for
  it, but no custom behaviour beyond the macOS default.

None of these are promises or dates. They describe where the current design
stops.

## Related pages

- [Architecture](architecture.md)
- [Rendering pipeline](rendering-pipeline.md)
- [Editing model](editing-model.md)
- [Security and privacy model](security-and-privacy-model.md)
- [Markdown syntax](../reference/markdown-syntax.md)
- [Supported file types](../reference/supported-file-types.md)
