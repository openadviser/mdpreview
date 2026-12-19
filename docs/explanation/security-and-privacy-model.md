# Security and privacy model

Pressing Space on a file you downloaded should not run code, reach the network
or read files it has no business reading. This page explains how MD Preview is
built to meet that goal, which layers do what, and where the trade-offs are.
The exact values (caps, policies, entitlements) are listed in
[Limits and security controls](../reference/limits-and-security-controls.md).
To report a vulnerability, follow [SECURITY.md](../../SECURITY.md). The privacy
statement is [PRIVACY.md](../../PRIVACY.md).

## The starting assumption: every document is hostile

Quick Look renders whatever you select, without asking. So MD Preview treats
everything that comes from a document as untrusted input: the Markdown text,
any HTML inside it, frontmatter, TeX, diagram source, link targets, image paths,
and the bytes of files next to the document.

No single layer is trusted to stop everything. Each layer assumes the one
before it might fail.

## Layer 1: the renderer produces inert HTML

The first line of defence is what the renderer is willing to emit.

- **Raw HTML is escaped.** markdown-it runs with `html: false`, so `<script>`
  or `<img onerror=…>` in a document appears as text. MD Preview does not try to
  sanitize HTML and pass some of it through, because there is no need to: no
  live HTML from the document ever reaches the page.
- **Math cannot run code.** KaTeX runs with `trust: false`, bounded macro
  expansion and size limits, and no macros kept between documents.
- **Diagrams run in strict mode.** Mermaid runs with `securityLevel: 'strict'`.
- **Frontmatter uses plain data.** The YAML core schema rejects custom tags
  and does not construct dates. Values are normalized before reaching the app.
- **Work is bounded.** Math, diagrams, frontmatter, highlighting, wikilinks and
  inline images all have size or count caps. Input over a cap degrades to plain
  text or a placeholder; it does not fail the preview or run unbounded.

## Layer 2: the page cannot load or run anything else

The renderer's output is placed into a page whose own rules forbid anything
the renderer should never have produced.

- **Content Security Policy.** `preview.html` sets
  `default-src 'none'`, allows scripts and stylesheets only from the bundle
  itself, images only from `data:` and the `mdpreview-asset:` scheme, fonts only
  from the bundle, and no connections, base URL changes or form submissions.
  Inline styles are allowed so that your custom CSS works; remote `url()` and
  `@import` in that CSS are still blocked.
- **No network, enforced natively too.** Before the page loads, the web view
  installs a WebKit content rule list that blocks every `http` and `https`
  request. CSP is the primary control and this is a second one. If the rule
  list cannot be compiled, the preview still loads under CSP alone and the
  failure is written to the system log. The Self-Test's **No-network defense**
  check shows whether the rule list installs.
- **No navigation.** The web view's navigation delegate allows only the bundled
  files. Every other navigation is cancelled, and requests for new windows are
  refused.
- **Links leave only when you click them.** A link opens only after an explicit
  click, and only if it is `http` or `https` with a host, or `mailto`. The URL
  is checked in JavaScript and again in Swift, and is then handed to macOS to
  open in your default app. Wikilinks, tags and in-page `#` links do nothing.

## Layer 3: local files go through one gate

A Markdown preview is not much use without its images, but a page that can read
files is a page that can leak them. MD Preview resolves this by never giving
the web view file access. The renderer rewrites each local image to an
`mdpreview-asset:` URL, and a native handler decides whether to serve it.

The handler's rules:

- **The token must match.** Each Quick Look preview, and each document window
  in the app, gets its own random token, which is part of every asset URL. A
  request with any other token is refused, so a stale or forged URL cannot be
  replayed against another document.
- **The path must stay inside the scope.** The scope is the document's folder.
  If an ancestor folder up to 8 levels up contains `.obsidian/`, the scope
  widens to that vault root. The walk stops at your home folder or `/`. The
  scope is only the boundary: a path is resolved from the note's own folder,
  and inside a vault the vault root is tried next only when no file exists at
  the first path.
- **The path must be relative and must not climb out.** Absolute paths, `~`,
  empty segments and NUL bytes are refused before any file is touched. `..`
  segments are resolved as text, so the path that is opened contains no `..`,
  and a path that ends up outside the scope is refused.
- **The file is opened safely.** It is opened without following a symbolic link
  at the last component and without waiting on a named pipe, checked to be a
  regular file under the size cap, and then the real path of the opened file is
  checked against the scope again. That real path comes from the opened file
  itself and is compared as text with the scope's real path, recorded when the
  scope was fixed, so no second lookup by name can point at a different file.
  All later reads use that opened file, never the path again. This closes the gap between checking a path and opening it,
  and a named pipe cannot hold a reader open while it waits for data.
- **A file that exists is final.** The vault-root fallback applies only when
  nothing exists at the note-relative path. A file there that cannot be opened,
  for example a symbolic link or a file without read permission, stops the
  lookup. Falling back there would quietly show a different file with the same
  name in place of the one the note refers to.
- **The bytes must be an image.** The file type is detected from its content,
  not its extension. Only common raster formats and SVG are served, and SVG is
  shown only through `<img>`, where it cannot run scripts.
- **Reads are budgeted.** There are caps per file, on the total bytes served to
  one Quick Look preview or one document window, and on concurrent reads. A
  document window's total covers everything it serves while it is open.

The same resolver and the same scope rules are used by Quick Look, by the app's
document windows and by HTML export, so there is one policy to reason about,
not three. HTML export calls the same file-opening code as the live preview
and reads at most its per-image limit from the opened file, so a file that
grows after the size check is refused rather than inlined.

HTML export also uses the scope that the window's preview fixed when the window
opened, rather than looking for a vault again. If the export searched again, a
`.obsidian` folder created above the note later, or a folder swapped for a
symbolic link, could widen the export's scope past the preview's, and the
export could embed an image from outside the folder the preview reads. With
one fixed scope, the export reads only files the preview may read. It reads
them again at export time and applies its own size limits, so it does not
always embed exactly the images the preview showed.

## Layer 4: process boundaries and entitlements

### The Quick Look extension

The extension runs in the App Sandbox with the hardened runtime. Its release
entitlements are:

- user-selected files, read-only;
- the App Group shared with the app;
- outgoing network client access, because WebKit starts its networking service
  even for local pages. CSP and the content rule list still block every request
  from the document;
- a read-only temporary exception for `/`.

Release signing also adds the team and application identifiers.

The temporary exception is the main trade-off in the design. A Quick Look extension
is only handed the file being previewed, so without a broader read right it
could not show the images next to it. The exception gives the sandbox a wide
read-only view, and the asset resolver described above enforces the real
limits. The sandbox still prevents writes, and the extension has no way to show
a file to the page except through the resolver.

### The companion app

The app is not sandboxed and runs with the hardened runtime. Apart from the team
and application identifiers that release signing adds, its only entitlement is
the App Group. It opens the files you choose and writes only where
you save or export. It uses the same hardened web view and the same asset
resolver as the extension, so a document opened in the app gets the same
rendering protections as one previewed in Quick Look.

The app also runs JavaScript outside a web view in one place: Word and
OpenDocument export, which runs the headless renderer in JavaScriptCore. That
only happens when you choose to export, and the input is size-capped before it
reaches the JavaScript context.

### The App Group

The app and the extension share data through `group.com.openadviser.mdpreview`.
Both sides treat what they read from it as untrusted:

- **Settings** are decoded field by field. An invalid value falls back to its
  default, and unknown theme IDs and math delimiters are dropped. Only the app
  writes settings; the extension only reads them.
- **The open-in-app handoff** passes a file path through the group, never
  through the `mdpreview://` URL, so another app cannot open an arbitrary file
  in MD Preview by opening a URL alone. The app reads and clears the slot once,
  accepts only an absolute path written within the last 60 seconds, and refuses
  paths inside Quick Look's temporary containers.

## Layer 5: exports are checked before they are written

An exported file is opened later, outside MD Preview's protections, so it gets
its own rules.

- **HTML export** contains no scripts at all. It carries its own CSP that
  allows only `data:` images and fonts and inline styles. Mermaid SVG is
  sanitized: event handlers are removed, links that are not internal fragments
  or `data:` are neutralized, and `<foreignObject>` elements are removed because
  they can carry arbitrary HTML. Remote images are replaced with placeholders,
  local images are inlined within size caps, and SVG files are never inlined.
- **Word and OpenDocument export** use the macOS HTML importer, which could
  fetch resources if given the chance. Before the importer sees anything, a
  validator rejects the export if the HTML contains any reference that could be
  fetched (other than `data:` images) and enforces size, element and image
  caps. A rejected export fails loudly rather than being silently stripped.

## Bounded work in Quick Look

Denial of service matters in a previewer because Quick Look runs on every
selection. The extension reads at most 8 MiB of a file and marks the preview as
truncated. A 6-second watchdog falls back to plain text if a render does not
finish. The code to pre-render inside the extension's own process is disabled,
because a script running away in an in-process JavaScript context cannot be
stopped from outside, while a web view's JavaScript runs in WebKit's separate
web-content process.

## Privacy

The privacy model follows from the security model: the preview has no network
access, so documents cannot report back to anyone. On top of that:

- there is no telemetry, analytics, crash-reporting SDK or account system;
- settings live in `settings.json` in the App Group container;
- the handoff slot (`pendingOpenPath`, `pendingOpenTimestamp`) lives in the App
  Group defaults and is cleared when the app reads it;
- the extension stores the last surface you chose in its own defaults;
- the app records in its own defaults whether you have completed onboarding;
- Self-Test results stay in the app unless you copy them with
  **Copy Diagnostics**.

Opening an allowed external link asks macOS to open it in your default browser
or mail app. What happens after that is outside MD Preview.

## Release integrity

Official builds are signed with a Developer ID certificate and the hardened
runtime, inside-out (nested code first, then the extension, then the app). The
release signing step also adds the team and application identifiers to the
entitlements and checks them against the embedded provisioning profiles, which
are needed to authorize the App Group. The app is notarized and stapled before
it is packaged, and the DMG is notarized and stapled as well, so Gatekeeper can
verify both. See [Release a new version](../how-to/release-a-new-version.md).

## Residual risks and trade-offs

- **Broad read entitlement.** The extension's sandbox does not by itself limit
  which files it can read. That limit is the asset resolver's job, which is why
  the resolver is strict and tested heavily.
- **Fail-open network rule.** If WebKit cannot compile the content rule list,
  the page relies on CSP alone. The failure is logged, and the Self-Test
  checks separately whether the rule list installs.
- **The app is not sandboxed.** Its protections come from the shared renderer,
  web view and resolver, not from the OS sandbox.
- **Rendering differences are not vulnerabilities.** A document that renders
  differently from another Markdown tool, or a large file that degrades as
  documented, is expected behaviour.

## Related pages

- [Architecture](architecture.md)
- [Rendering pipeline](rendering-pipeline.md)
- [Design decisions](design-decisions.md)
- [Limits and security controls](../reference/limits-and-security-controls.md)
- [Include images and local files](../how-to/include-images-and-local-files.md)
