# Rendering pipeline

This page explains what happens between the bytes of a Markdown file and the
page you see, and why each step is where it is. For the exact syntax that each
step accepts, see [Markdown syntax](../reference/markdown-syntax.md). For the
numeric limits, see [Limits and security controls](../reference/limits-and-security-controls.md).

## The shape of the pipeline

Rendering is split into two halves.

1. **A pure render function** (`renderToHTML` in `shared/src/core/pipeline.ts`)
   takes a render request and returns HTML strings plus some statistics. It has
   no DOM, no `window` and no network access.
2. **The viewer** (`viewer.bundle.js`) takes that result and puts it on the page:
   it mounts or patches the DOM, applies the theme and appearance, runs Mermaid
   and handles clicks.

Everything that interprets document text happens in the first half. The second
half only deals with presentation. This split is the reason the same renderer
can run in a web view, in a Node test runner, and headlessly in JavaScriptCore
for Word and OpenDocument export, and produce the same output each time.

```text
Markdown text
  -> split frontmatter
  -> markdown-it (flavor plugins, KaTeX math, highlight.js, source map)
  -> prepend Properties panel
  -> rewrite local image URLs to mdpreview-asset:
  -> render the source view
  -> count Mermaid placeholders
  = RenderResult { html, sourceHtml, needsMermaid, mermaidTheme, properties, stats, assetRefs }

viewer: mount or patch DOM -> theme + appearance -> Mermaid (if needed, lazily)
```

## Before the renderer: the native host

The host decides what text reaches the renderer.

- **Quick Look** reads the file with a hard cap of 8 MiB. A larger file is cut
  at the cap and a visible note is put at the top, so the bounding happens
  before any byte reaches JavaScript. Quick Look decodes leniently as UTF-8,
  because it only ever reads.
- **The app** renders the whole document buffer. Its text has already been
  decoded losslessly in the file's own encoding (see
  [Editing model](editing-model.md)).

The host also builds the rest of the request from settings: which feature
groups are on, which math delimiters are enabled, the frontmatter mode, the
theme and custom CSS, the light or dark appearance, and a random token for
image URLs (one per Quick Look preview or document window).

## Stage 1: frontmatter

Only a leading block delimited by `---` lines counts as frontmatter. It is
split off before parsing so that markdown-it never sees it, and it is parsed as
YAML with the core schema. Dates stay strings, and the renderer normalizes
non-finite numbers to null before crossing the bridge. Malformed YAML, or YAML that
is not a mapping, leaves the document unchanged rather than failing the render.

The split also records the line where the body starts. The source map in stage
2 adds that offset back, so line numbers in the output always refer to the whole
file.

## Stage 2: markdown-it and its plugins

A fresh markdown-it instance is built for every render. The base configuration
is fixed:

- `html: false`, so raw HTML in a document is escaped and shown as text;
- `linkify: true`, so bare URLs can become links when the GFM group is on;
- `typographer: false`, so quotes and dashes are left as typed.

Feature groups are then added as plugin sets, not as separate code paths:

- **GFM**: tables, strikethrough and bare-URL links, plus footnotes, task
  lists and definition lists. The first three are built into markdown-it and
  are on in its default preset, so when GFM is off the renderer switches them
  off explicitly. The other three are plugins that are only added when GFM is
  on. With GFM off, that syntax is shown as plain text; the Obsidian, math
  and Mermaid groups and the frontmatter setting are not affected.
- **Obsidian**: comments first (so `%%…%%` is gone before any other inline
  rule sees it), then callouts, highlights, wikilinks, tags and block
  references.
- **Math**: the KaTeX rules, with the delimiters from settings.
- **Mermaid**: a fence override that turns ` ```mermaid ` blocks into inert
  placeholders.

Treating each group as a list of plugins keeps every group testable on its own
and means a new syntax is a new plugin, not a new branch through the code.

### Math is rendered here, not later

KaTeX runs inside the markdown-it pass and replaces each formula with finished
HTML. There is no typesetting step after the page is shown. That has three
effects:

- the page does not reflow after it first appears;
- math works the same in every host, including the headless exporter;
- the KaTeX stylesheet can be loaded only for documents that contain math.

Because formulas come from untrusted documents, KaTeX runs with `trust: false`,
a bounded macro expansion and size, and no macros carried between documents.
The delimiter scanner is bounded too: it searches a limited distance for a
closing marker, so a line full of unmatched `$` signs stays cheap. The `$`
delimiter has a currency guard, so text like "costs $5 and $10" stays text.

### Code highlighting is rendered here too

highlight.js runs during the same pass. It only highlights fences whose
language is on an allowlist (or a known alias), and it never guesses the
language. Guessing would be slower and would make output depend on content in
ways that are hard to predict. Very long code blocks are left unhighlighted.

### The source map

A final core rule stamps `data-source-start` and `data-source-end` on top-level
blocks (paragraphs, headings, blockquotes, lists, tables, rules and fences) and
on every list item at any depth. These are the line ranges that make block
editing in the app possible: clicking a block tells the app exactly which lines
to replace. Blocks that do not carry these attributes, such as callouts and
display math, cannot be block-edited.

The attributes are always emitted, even in read-only Quick Look, so there is
only one render path. Export removes them.

## Stage 3: Properties panel

If frontmatter exists, it is rendered according to the frontmatter setting: as
a Properties table, as the raw block, or not at all. The panel is added as a
plain HTML string after markdown-it has run, so it never carries source-map
attributes.

## Stage 4: image URL rewriting

Local image references are rewritten to
`mdpreview-asset://<token>/<encoded path>`, and each normalized path is recorded.
Remote `http(s)` references are left as written; the page's security policy
then stops them from loading. `data:` images are accepted only as base64 images
within size limits; anything else becomes a placeholder.

Doing this in the renderer means the page never contains a `file:` URL. Every
local read goes through the native resolver, which applies the same rules in
every host. See [Security and privacy model](security-and-privacy-model.md).

## Stage 5: the source view

The **Source** surface is rendered in the same pass, from the original text
including frontmatter, and highlighted with the Markdown grammar. Producing it
together with the rendered view makes the **Rendered**/**Source** toggle
instant: it only shows and hides two panes that already exist.

Above 256,000 bytes, the source view falls back to escaped plain text with a
notice and embeds only that many bytes. When the app re-renders after an edit
and the source pane is hidden, it skips this stage and keeps the old pane
marked as stale, so commits do not pay for highlighting text nobody is looking
at.

## Stage 6: Mermaid detection

The renderer does not draw diagrams. It counts the surviving placeholders and
sets `needsMermaid`. Over the per-document and per-diagram limits, a Mermaid
fence becomes an ordinary code block, so the viewer never hands it to Mermaid.

## The viewer

The viewer validates every incoming request field by field before using it. A
request with the wrong schema version, an invalid field, or a render that
throws ends in a plain-text fallback instead of a broken page.

### Loading only what a document needs

`preview.html` loads only the viewer, the base stylesheet and the print
stylesheet (used only when printing). Everything else is pulled in on demand:

- the renderer bundle, before the first render;
- the KaTeX stylesheet, only when the result contains math;
- the theme stylesheet, and the custom CSS as the last `<style>` element, so it
  wins the cascade;
- Mermaid, only when the document has diagrams and the rendered surface is
  visible.

Mermaid is the largest dependency and the only part that needs a live DOM, so
it is the last thing to run. It renders with `securityLevel: 'strict'` and a
theme picked from the appearance. Mermaid cannot re-theme a finished SVG, so
when the appearance changes the viewer restores the placeholders and draws the
diagrams again. Everything else switches appearance through CSS classes without
a re-render.

### Mount or patch

On the first render, the viewer mounts the HTML wholesale. When the app
re-renders after a block edit, it compares the old and new top-level blocks,
keeps the unchanged prefix and suffix, and replaces only the blocks in between.
Mermaid diagrams outside the changed range keep their drawn SVG. This avoids a
full repaint, a flash of the whole page, and a lost scroll position on every
keystroke-sized change.

## Quick Look specifics

Quick Look renders in the web view. A wall-clock watchdog of 6 seconds bounds
the whole preview: if the web view has not reported a finished render by then,
the extension shows the document as plain text. The code also contains a path
that pre-renders in JavaScriptCore inside the extension process. It is turned
off, because a runaway script in an in-process JavaScript context cannot be
interrupted from another thread. JavaScript in a web view runs in WebKit's
separate web-content process instead.

## Export reuses the pipeline

Export does not have its own Markdown parser.

- **HTML** captures the rendered pane after KaTeX, fonts and Mermaid have
  settled. The document is first re-rendered in light appearance with the
  default Mermaid theme, and your view is restored afterwards. The capture is
  then assembled into one standalone file with inlined styles, fonts and
  images.
- **PDF** prints the live web view through the print stylesheet.
- **Word and OpenDocument** run `generator.bundle.js` headlessly with a fixed
  profile in which math becomes its TeX source and diagrams become their source
  text. The resulting HTML is converted by macOS text system importers.

[Export formats](../reference/export-formats.md) lists what each format keeps
and loses, and [Export a document](../how-to/export-a-document.md) shows how to
use them.

## Related pages

- [Architecture](architecture.md)
- [Editing model](editing-model.md)
- [Design decisions](design-decisions.md)
- [Write math and diagrams](../how-to/write-math-and-diagrams.md)
- [Use Obsidian syntax](../how-to/use-obsidian-syntax.md)
