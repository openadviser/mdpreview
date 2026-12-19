# Markdown syntax

This page lists the Markdown syntax that MD Preview renders, grouped by the feature group that controls it. The same renderer runs in Quick Look, in the app's document windows, in the settings live preview, and in HTML and PDF export. Word and OpenDocument export use a reduced profile; see [Export formats](export-formats.md).

For task-oriented guides, see [Write math and diagrams](../how-to/write-math-and-diagrams.md), [Use Obsidian syntax](../how-to/use-obsidian-syntax.md), and [Include images and local files](../how-to/include-images-and-local-files.md). For how the renderer processes a document, see [Rendering pipeline](../explanation/rendering-pipeline.md).

## Feature groups

| Group | Settings label | Default | Controls |
|---|---|---|---|
| Base | none (always on) | on | CommonMark syntax |
| GFM | **GitHub Flavored Markdown (tables, task lists, strikethrough)** | on | Tables, strikethrough, bare-URL links, footnotes, task lists, definition lists |
| Obsidian | **Obsidian basics (callouts, ==highlight==, wikilinks, embeds)** | on | Callouts, highlights, comments, wikilinks, embeds, tags, block IDs |
| Math | **Math (KaTeX)** | on | Math spans and blocks, with the delimiters enabled under **Math delimiters** |
| Mermaid | **Diagrams (Mermaid)** | on | ` ```mermaid ` fences rendered as diagrams |
| Frontmatter | **YAML frontmatter** | **Properties table** | How a leading YAML block is shown |

The **Flavor preset** setting only sets the GFM and Obsidian toggles. See [Settings](settings.md#markdown-tab).

With the GFM toggle off, as with the **CommonMark Strict** preset, GFM syntax is not recognized: a table shows as lines of text with `|` characters, `~~text~~` keeps its tildes, and a bare URL is plain text. Autolinks in angle brackets (`<https://…>`) are CommonMark and still become links.

## Base syntax (always on)

The parser is markdown-it 15 with these options:

| Option | Value | Effect |
|---|---|---|
| `html` | `false` | Raw HTML in the document is escaped and shown as text. It is never rendered. |
| `linkify` | `true` | Bare URLs such as `https://example.com` become links when the GFM group is on. |
| `typographer` | `false` | No smart quotes, dashes, or other typographic replacements. |

Supported in every profile:

- Headings (ATX `#` and setext), paragraphs, line breaks, block quotes, ordered and unordered lists, thematic breaks.
- Emphasis, strong emphasis, inline code, fenced code blocks, indented code blocks.
- Inline links, reference links, autolinks (`<https://…>`), images, reference-style images.
- Backslash escapes and HTML entities.

### Links

| Link target | Result of a click |
|---|---|
| `http:` or `https:` URL with a host | Opens in the default browser. |
| `mailto:` URL | Opens in the default mail app. |
| Anything else: relative paths, `#fragment`, `file:` | Nothing happens. The preview never navigates. |

markdown-it does not create links for `javascript:`, `vbscript:`, `file:`, or `data:` targets, except `data:image/gif`, `data:image/png`, `data:image/jpeg`, and `data:image/webp`.

Headings do not get `id` attributes, so in-page links such as `[Intro](#intro)` have no target.

In the app's **Edit** mode on the **Rendered** surface, a plain click on a link inside an editable block opens the block editor. ⌘-click follows the link. See [Menus and keyboard shortcuts](menus-and-keyboard-shortcuts.md#block-editor).

### Images

| Reference | Result |
|---|---|
| Relative path, for example `![](img/a.png)` or `![](../assets/a.png)` | Loaded from disk through the asset resolver, relative to the document's folder. In an Obsidian vault, a path not found there is tried from the vault root. See [Limits and security controls](limits-and-security-controls.md#local-files-and-images). |
| `http:`, `https:`, or protocol-relative `//` URL | Left in the HTML but blocked. Remote images never load. |
| `data:image/<type>;base64,…` | Shown if it is at most 2,000,000 characters and the document total stays at most 8,000,000 characters. Otherwise replaced by **[image too large]**. |
| Absolute path, `~` path, or a `..` path that leaves the document's folder (or its vault) | Rejected. The image does not load. |

## GFM group

| Syntax | Example | Output |
|---|---|---|
| Tables | Pipe tables with a `---` delimiter row; `:---`, `:---:`, `---:` set column alignment | `<table>` |
| Strikethrough | `~~text~~` | `<s>` |
| Bare-URL links | `https://example.com`, `www.example.com` | A link, as if written as an autolink |
| Footnotes | `Text[^1]` and `[^1]: Note` | Superscript reference and a footnotes section. Footnote links do not scroll. |
| Task lists | `- [ ] todo`, `- [x] done` | Disabled checkboxes. They cannot be toggled. |
| Definition lists | `Term` then `: definition` | `<dl>`, `<dt>`, `<dd>` |

## Obsidian group

### Callouts

```markdown
> [!warning] Optional title
> Body text, **Markdown** allowed.
```

- The first line of a block quote must be `[!type]`, optionally followed by `+` or `-` and a title.
- The type is lowercased and reduced to `a-z`, `0-9`, and `-`. An empty result becomes `note`.
- Without a title, the title is the type with its first letter capitalized, for example `Warning`.
- `+` and `-` (foldable callouts) are accepted. The callout always renders open.
- Any type is accepted. These types have their own accent color; types that share a row share a color. Other types use the theme's default accent.

| Types |
|---|
| `note`, `info` |
| `tip`, `success`, `check` |
| `question`, `help`, `faq`, `example` |
| `warning`, `caution`, `attention` |
| `danger`, `error`, `failure`, `bug` |
| `quote`, `cite` |

Output: `<div class="callout callout-<type>" data-callout="<type>">` containing `div.callout-title` and `div.callout-content`.

### Highlights

`==text==` renders as `<mark>text</mark>`.

### Comments

| Form | Rule |
|---|---|
| Inline | `%%hidden%%` inside a paragraph is removed with its markers. |
| Block | A line that starts with `%%` begins a comment. It ends at the next line that contains `%%`. All those lines are removed. |
| Unclosed | A `%%` with no closing `%%` is shown as text. |

### Wikilinks

| Syntax | Displayed text |
|---|---|
| `[[Note]]` | `Note` |
| `[[Note#Heading]]` | `Note > Heading` |
| `[[Note\|Alias]]` | `Alias` |

- Wikilinks render as styled links (`a.wikilink`) that do not navigate.
- The closing `]]` must be on the same line and within 1,024 characters of the opening `[[`.

### Block references

`[[Note#^id]]`, `[[#^id]]`, and `[[^id]]` render as a placeholder chip with the tooltip **Not available in preview**.

### Embeds

| Syntax | Result |
|---|---|
| `![[photo.png]]` | Image. The target is resolved like a relative image path. |
| `![[photo.png\|200]]` | Image with `width="200"`. |
| `![[photo.png\|200x100]]` | Image with `width="200"` and `height="100"`. |
| `![[photo.png\|Caption]]` | Image with alt text `Caption`. |
| `![[Note]]`, `![[file.pdf]]` | Placeholder chip with the tooltip **Not available in preview**. |

Embeds are treated as images when the target ends in `.png`, `.jpg`, `.jpeg`, `.gif`, `.svg`, `.webp`, `.bmp`, `.ico`, `.avif`, `.heic`, `.tif`, or `.tiff`. Whether the file then loads depends on its content; see [Supported file types](supported-file-types.md#local-images).

### Tags

- `#tag` and nested `#area/subarea` render as `<span class="tag">`.
- Allowed characters: Unicode letters, Unicode digits, `_`, `-`, `/`.
- A tag must contain at least one letter, so `#42` is text.
- Hex color forms (`#fff`, `#ffff`, `#ffffff`, `#ffffffff`) are text.
- The `#` must be at the start of the text, follow whitespace, or follow one of these characters: `(` `[` `{` `<` `"` `'` `` ` `` `*` `_` `~`. So `a#b` and URL fragments such as `page/#section` are not tags.
- Inline code is never parsed for tags.

### Block IDs

A trailing ` ^blockid` at the end of a line is removed from the output. The ID starts with a letter or digit and continues with letters, digits, `_`, or `-`. It must follow whitespace and be the last thing on its line.

## Math

Math is rendered with KaTeX 0.19.1 when the document is rendered. Output contains KaTeX HTML and MathML. Fonts are bundled.

| Delimiter | Kind | Can be turned off |
|---|---|---|
| `$…$` | Inline | No |
| `$$…$$` | Display. Inline on one line, or a multi-line block. | No |
| `\(…\)` | Inline | Yes |
| `\[…\]` | Display. Inline on one line, or a multi-line block. | Yes |
| ` ```math ` fence | Display | Yes |

A `$` does not open inline math when:

- it is followed by a digit (`$5`, `$10`),
- it is followed by a space, a tab, or the end of the line,
- it is escaped as `\$`,
- it is part of `$$`,
- the next unescaped `$` on the same line is more than 1,000 characters away or missing,
- the closing `$` follows a space,
- the content between the two `$` is empty or only whitespace.

KaTeX options:

| Option | Value |
|---|---|
| `trust` | `false` |
| `strict` | `"warn"` |
| `throwOnError` | `false`: parse errors render inline as KaTeX error text |
| `maxExpand` | `1000` |
| `maxSize` | `50` |

Size limits are listed in [Limits and security controls](limits-and-security-controls.md#rendering-limits).

## Mermaid diagrams

````markdown
```mermaid
flowchart LR
  A --> B
```
````

- A fence whose info string starts with `mermaid` renders as a diagram when **Diagrams (Mermaid)** is on.
- Diagrams are drawn by the bundled Mermaid 12 with `securityLevel: 'strict'`.
- The Mermaid theme is `default` in light appearance and `dark` in dark appearance.
- The Mermaid script loads only for documents that contain at least one diagram.
- With the toggle off, the fence is an ordinary code block.
- A document renders at most 50 diagrams. A diagram source over 20,000 characters is not drawn. Fences past either limit stay ordinary code blocks.

## Code blocks

- The first word of the fence info string is the language. It is case-insensitive.
- Highlighting uses highlight.js. There is no language auto-detection.
- A missing or unknown language renders as plain, escaped text.
- A code block longer than 128,000 UTF-16 code units is not highlighted.

Highlighted languages:

`bash`, `c`, `clojure`, `cmake`, `cpp`, `csharp`, `css`, `dart`, `diff`, `dockerfile`, `elixir`, `erlang`, `go`, `gradle`, `graphql`, `groovy`, `haskell`, `http`, `ini`, `java`, `javascript`, `json`, `julia`, `kotlin`, `less`, `lua`, `makefile`, `markdown`, `nginx`, `objectivec`, `perl`, `php`, `powershell`, `python`, `r`, `ruby`, `rust`, `scala`, `scss`, `shell`, `sql`, `swift`, `typescript`, `vbnet`, `xml`, `yaml`.

Aliases:

| Alias | Language |
|---|---|
| `c++`, `h`, `hpp` | `cpp` |
| `c#`, `cs` | `csharp` |
| `docker` | `dockerfile` |
| `golang` | `go` |
| `htm`, `html` | `xml` |
| `js`, `jsx`, `mjs` | `javascript` |
| `kt` | `kotlin` |
| `md`, `mdown` | `markdown` |
| `objc`, `obj-c` | `objectivec` |
| `ps`, `ps1` | `powershell` |
| `py` | `python` |
| `rb` | `ruby` |
| `rs` | `rust` |
| `sh` | `shell` |
| `shell`, `zsh` | `bash` |
| `toml` | `ini` |
| `ts`, `tsx` | `typescript` |
| `yml` | `yaml` |
| `plain`, `plaintext`, `text`, `txt` | no highlighting |

## Frontmatter

A frontmatter block is recognized only at the very start of the file:

```markdown
---
title: Notes
tags: [draft, ideas]
---
```

- The opening and closing lines are `---`, optionally followed by spaces or tabs. LF and CRLF line endings are accepted.
- The block uses the YAML core schema: dates stay strings, `~` means null, and custom tags are not supported.
- If the YAML is malformed, or its top level is not a mapping, the block is not treated as frontmatter and renders as ordinary Markdown.
- An empty block (`---` followed by `---`) is removed and shows nothing.
- A `---` later in the document is a thematic break or a setext heading underline.

Display, set by **YAML frontmatter** in [Settings](settings.md#general-tab):

| Setting | Stored value | Display |
|---|---|---|
| **Properties table** | `table` | A properties table. Lists show as chips, nested mappings as nested tables. |
| **Show raw** | `raw` | The original block, as YAML source. |
| **Hidden** | `hidden` | Nothing. |

The **Source** surface always shows the frontmatter as written.

Values that exceed a limit are replaced:

| Placeholder | Cause |
|---|---|
| `[circular reference]` | A YAML alias refers back to its own ancestor. |
| `[max depth exceeded]` | Nesting deeper than 8 levels. |
| `[unsupported value]` | A value that cannot be represented as JSON. |
| `[budget exceeded]` | More than 5,000 values or 200,000 output characters in total. |
| trailing `…` | A string longer than 4,096 characters, or a key longer than 256 characters. |

Mappings keep their first 100 keys and lists keep their first 200 items. The keys `__proto__`, `constructor`, and `prototype` are dropped.

## Source surface

The **Source** surface shows the whole file, including frontmatter, highlighted with the `markdown` grammar.

Files larger than 256,000 bytes of UTF-8 show the first 256,000 bytes as plain text with the notice **This document is too large to display with syntax highlighting; showing truncated plain text.** In the app, **Edit** mode on the **Source** surface uses a separate native editor without this limit.

## Not supported

| Syntax | Behavior |
|---|---|
| Raw HTML | Escaped and shown as text. |
| Heading anchors | Headings have no `id`; in-page links have no target. |
| In-page and footnote navigation | Clicking a `#…` link does nothing. |
| Wikilink navigation | Wikilinks do not open other notes. |
| Note embeds and block references | Shown as placeholder chips. |
| Interactive task lists | Checkboxes are disabled. |
| Typographic replacements | Quotes and dashes are shown as typed. |

## Output class names

Use these selectors in custom CSS. See [Customize appearance](../how-to/customize-appearance.md) and the CSS variables in [Settings](settings.md#css-custom-properties).

| Element | Selector |
|---|---|
| Rendered document | `.mdpreview-preview.markdown-body` |
| Source view | `.mdpreview-source`, `pre.source-code` |
| Callout | `.callout`, `.callout-<type>`, `.callout-title`, `.callout-content` |
| Highlight | `mark` |
| Tag | `.tag` (attribute `data-tag`) |
| Wikilink | `a.wikilink` (attribute `data-href`) |
| Embedded image | `img.wikilink-embed` |
| Placeholder chip | `.md-embed.md-embed-unsupported` |
| Task list | `ul.contains-task-list`, `li.task-list-item`, `input.task-list-item-checkbox` |
| Code block | `pre > code.hljs`, `code.language-<name>` |
| Mermaid diagram | `pre.mermaid` |
| Math | `.katex`, `.katex-display`, `.katex-error` |
| Properties table | `.properties`, `table.properties-table`, `.property-key`, `.property-value`, `.property-chip` |
| Raw frontmatter | `.properties.properties-raw` |
| Oversized image placeholder | `.mdpreview-asset-placeholder` |
