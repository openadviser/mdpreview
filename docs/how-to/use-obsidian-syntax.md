# Use Obsidian syntax

This guide shows which Obsidian Markdown extensions MD Preview renders, how to
write them, and what to expect from features that need a full Obsidian vault.

## Turn the Obsidian features on or off

The Obsidian features are on by default.

1. Open MD Preview and select the **Markdown** tab.
2. Under **Feature groups**, turn **Obsidian basics (callouts, ==highlight==,
   wikilinks, embeds)** on or off.

You can also pick a **Flavor preset**. A preset sets the GitHub and Obsidian
switches in one step and leaves **Math (KaTeX)** and **Diagrams (Mermaid)** as
they are:

| Preset | GitHub Flavored Markdown | Obsidian basics |
|---|---|---|
| **Smart Superset (CommonMark + GFM + Obsidian)** | on | on |
| **GitHub-like (strict — Obsidian off)** | on | off |
| **CommonMark Strict** | off | off |

With GitHub Flavored Markdown off, tables, `~~strikethrough~~`, bare-URL links,
task lists, footnotes and definition lists show as plain text.

The setting applies to Quick Look and the app.

## Add a callout

Start a blockquote with `[!type]`:

```markdown
> [!warning] Back up first
> This step deletes the old cache.
```

- The type can be any word. MD Preview lowercases it and keeps only the letters
  `a` to `z`, digits, and hyphens. An empty type becomes `note`.
- These types have their own accent color: `note`, `info`, `tip`, `success`,
  `check`, `question`, `help`, `faq`, `example`, `warning`, `caution`,
  `attention`, `danger`, `error`, `failure`, `bug`, `quote`, `cite`. Other types
  use the default accent.
- Without a title, the callout shows the type with a capital first letter, for
  example **Warning**.
- The body can contain any Markdown, including lists, code, and nested
  callouts.
- The fold markers `+` and `-` (`> [!tip]- Title`) are accepted, but the
  callout always shows open.

## Highlight text

```markdown
This is ==important==.
```

## Hide comments

Text between `%%` markers is not shown:

```markdown
Visible text %%hidden note%% more visible text.

%%
A hidden block.
It can span several lines.
%%
```

A block comment starts on a line that begins with `%%` and ends at the next
`%%`. A `%%` without a matching closing `%%` is shown as text.

## Link to other notes

```markdown
[[Project plan]]
[[Project plan#Timeline]]
[[Project plan|the plan]]
```

Wikilinks render as styled links, but they do not open anything when clicked.
MD Preview previews one file at a time and does not look up other notes.
`[[Note#Heading]]` is shown as **Note > Heading**, and `[[Note|Alias]]` shows
the alias.

## Embed images

```markdown
![[diagram.png]]
![[diagram.png|300]]
![[diagram.png|300x200]]
![[diagram.png|Architecture overview]]
```

- A number sets the width; `WIDTHxHEIGHT` sets both. Any other text after `|`
  becomes the image's alternative text.
- Embeds work for files ending in `.png`, `.jpg`, `.jpeg`, `.gif`, `.svg`,
  `.webp`, `.bmp`, `.heic`, `.tif`, and `.tiff`.
- Obsidian finds an embedded file anywhere in the vault by name. MD Preview
  does not. Write the path relative to the note's folder, for example
  `![[diagram.png]]` for a file next to the note or
  `![[../attachments/diagram.png]]`, or relative to the vault root, for example
  `![[attachments/diagram.png]]`.

To see how MD Preview finds the file and which folder it treats as the vault
root, see
[Include images and local files](include-images-and-local-files.md#know-which-folder-paths-start-from).

## Use tags

```markdown
#project #area/research
```

Tags render as styled labels. A tag:

- contains letters, digits, `_`, `/`, or `-`, and at least one letter, so
  `#42` is not a tag;
- is not a hex color such as `#fff`;
- must follow a space, the start of a line, or one of `(`, `[`, `{`, `<`, `"`,
  `'`, `` ` ``, `*`, `_`, `~`, so the `#` in a URL is not a tag.

## Use block IDs

A block ID at the end of a line, such as `^summary`, is removed from the
rendered output, as in Obsidian's reading view.

## Know what does not work

MD Preview does not support these. Some need a vault index, and others need
interaction that the preview does not offer:

| Syntax | What you see |
|---|---|
| `![[Other note]]` (embedding a note or any non-image file) | A chip with the note name. Its tooltip says **Not available in preview**. |
| `[[#^block-id]]` or `[[^block-id]]` (block references) | The same chip. |
| `[[Note]]` (wikilinks) | A styled link that does not navigate. |
| Folding callouts | The callout is always open. |
| Task checkboxes | Shown, but cannot be checked or unchecked. |

## Related

- [Markdown syntax reference](../reference/markdown-syntax.md)
- [Include images and local files](include-images-and-local-files.md)
- [Settings reference](../reference/settings.md)
- [Design decisions](../explanation/design-decisions.md)
