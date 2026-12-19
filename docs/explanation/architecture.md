# Architecture

MD Preview is a native macOS shell around a portable, offline Markdown renderer.
This page explains how the parts fit together and why they are split the way
they are. For the security side of the same structure, read
[Security and privacy model](security-and-privacy-model.md).

## Two layers

The repository has two layers with a deliberately narrow boundary between them.

- `shared/` is the renderer, written in TypeScript. Its core turns Markdown into
  HTML with markdown-it, KaTeX and highlight.js, and it knows nothing about
  AppKit, Quick Look or entitlements. The build produces a static web bundle in
  `shared/dist/web`.
- `apple/` holds everything that is specific to macOS: the Quick Look extension,
  the companion app, the Swift side of the bridge, the asset resolver, the
  settings store, document handling and export. Its Xcode project is generated
  from `apple/project.yml` by XcodeGen.

The split exists so that the part that interprets untrusted Markdown is one
deterministic function that can be tested in Node, and so that the native code
only has to solve native problems: file access, sandboxing, windows, menus and
documents.

## One renderer, several hosts

The same web bundle is used in four places:

```text
MD Preview.app (companion app, not sandboxed)
 |
 +-- Document windows ........ WKWebView + web bundle (block editing, export)
 |                             NSTextView (raw source editing)
 +-- Settings window ......... WKWebView + web bundle (live preview, Self-Test)
 +-- File > Export > Word/ODT  JavaScriptCore + generator.bundle.js (headless)
 |
 +-- PreviewExtension.appex (Quick Look extension, sandboxed)
      +-- WKWebView + web bundle (read-only preview)
      +-- Contents/Resources/web  <- the one embedded copy of the bundle
```

There is only one copy of the web bundle in the installed app. It lives inside
the Quick Look extension at `Contents/Resources/web`, and the app locates it
there. The bundle carries a `manifest.json` with a SHA-256 digest for every
asset, which the built-in Self-Test uses to detect a stale or partial copy.

Each host tells the renderer what it is allowed to do through a small
capabilities object: whether editing is allowed, whether export is allowed,
and whether the in-page toolbar is shown. Quick Look sets editing and export
off and turns the in-page toolbar on, so it gets the **Rendered**, **Source**
and **Open in MD Preview** buttons. The document window turns the in-page
toolbar off because it has native toolbar controls instead.

## The web bundle

The build produces three JavaScript bundles:

| Bundle | Loaded by | Role |
|---|---|---|
| `viewer.bundle.js` | `preview.html`, always | Owns the DOM: bridge shim, surface toggle, themes and appearance, block editing, link interception, lazy Mermaid |
| `renderer.bundle.js` | The viewer, on demand | The pure render function (markdown-it, plugins, KaTeX, highlight.js) |
| `generator.bundle.js` | JavaScriptCore in the app | The same renderer without a DOM, used for Word and OpenDocument export |

Keeping the viewer separate from the renderer keeps the always-loaded script
small. The renderer is injected the first time a document is rendered. Mermaid
and the KaTeX stylesheet are loaded only when a document needs them. The
[Rendering pipeline](rendering-pipeline.md) page covers this in detail.

## The bridge

Native code and the web page talk through a typed contract.

- Native to web: Swift calls functions on `window.mdpreview` (for example
  `renderDocument`, `setMode`, `setAppearance`, `applyDocumentText`) with
  `callAsyncJavaScript` and structured arguments, never by building JavaScript
  strings.
- Web to native: the page posts messages to the `mdHost` script message
  handler. Messages include `ready`, `rendered`, `error`, `openURL`,
  `modeChanged`, `editApplied` and `requestOpenInApp`.

The bundle never touches `window.webkit` directly. A small host shim is
installed instead, which keeps the renderer free of platform code.

`shared/src/bridge/host-contract.ts` is the single source of truth for every
message and field. `node scripts/gen-contract.mjs` produces the Swift mirror
`apple/Shared/BridgeContract.swift` and a field manifest,
`apple/contract-fields.generated.json`. CI regenerates both and fails if they
differ from what is committed, and the Swift contract tests check the two sides
against each other. The contract carries a schema version (currently 2), and the
viewer refuses a request with a different version and shows plain text instead.
The full message list is in the
[Renderer bridge contract](../reference/renderer-bridge-contract.md) reference.

Line ranges that cross the bridge are always 0-based, end-exclusive and counted
over the whole file, including frontmatter. Fixing one convention for both sides
removes a whole class of off-by-one bugs in block editing.

## Local files: the asset scheme

The web view never reads the file system directly. When the renderer finds a
local image reference, it rewrites it to
`mdpreview-asset://<render-token>/<encoded path>`. A native URL scheme handler,
`AssetResolver`, answers those requests. It checks the token, resolves the path
inside an allowed folder, opens the file safely, checks the bytes are an image,
and streams them back.

This keeps all file access in Swift, where the rules can be enforced in one
place for Quick Look, the document window and HTML export. The rules themselves
are described in [Security and privacy model](security-and-privacy-model.md).

## Shared state: the App Group

The app and the extension are separate processes with separate containers.
They share the App Group `group.com.openadviser.mdpreview` for two things:

- **Settings.** The app writes one JSON file, `settings.json`, in the group
  container. The extension reads it on every preview. Decoding is tolerant per
  field, so one bad value falls back to its own default without discarding the
  rest.
- **The open-in-app handoff.** When you click **Open in MD Preview** in Quick
  Look, the extension writes the file's path to the App Group and then opens the
  `mdpreview://` URL. The app reads and clears that slot once. The URL itself
  carries no path.

The extension keeps the last surface you chose (rendered or source) in its own
local defaults, not in the App Group, so a preview never depends on the
extension being able to write to shared storage.

## Documents in the app

The app is a SwiftUI application whose launch surface is the settings window.
Markdown files are classic AppKit `NSDocument` documents, so opening, saving,
autosave and undo follow standard macOS behaviour. Each document
window holds one web view and, when you edit the raw source, one native
`NSTextView`. The [Editing model](editing-model.md) page explains how the two
editors share one text buffer.

The app registers as an **Alternate** editor for Markdown. It shows up in
**Open With** but never becomes the default app for `.md` files.

## Generated and vendored files

- `apple/mdpreview.xcodeproj` is generated from `apple/project.yml` and ignored
  by Git.
- `apple/Shared/BridgeContract.swift` and `apple/contract-fields.generated.json`
  are generated from the TypeScript contract and committed.
- `shared/dist/web` is a build output and ignored. `scripts/embed-bundle.sh`
  copies it into the extension.
- KaTeX assets and Mermaid are vendored so that nothing is fetched at runtime.
- `shared/THIRD_PARTY_LICENSES.txt` is generated from the shipped dependency
  closure and embedded in the bundle, next to the project `LICENSE` and
  `NOTICE`.

## Release boundary

Contributor builds need no Apple credentials and are unsigned. Official releases
are signed inside-out with a Developer ID certificate and the hardened runtime,
notarized and stapled, then packaged as a DMG that is signed and notarized
in turn. Each signing stage runs only when its complete set of credentials is
present, so a fork can tag a build without secrets and still get unsigned artifacts. See
[Release a new version](../how-to/release-a-new-version.md) for the procedure
and [Design decisions](design-decisions.md) for why distribution works this way.

## Related pages

- [Rendering pipeline](rendering-pipeline.md)
- [Editing model](editing-model.md)
- [Security and privacy model](security-and-privacy-model.md)
- [Renderer bridge contract](../reference/renderer-bridge-contract.md)
- [Scripts](../reference/scripts.md)
- [Build from source](../how-to/build-from-source.md)
