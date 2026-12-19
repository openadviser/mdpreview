# Export formats

MD Preview exports the front document from the app's **File** › **Export** menu. Quick Look previews cannot export.

For step-by-step instructions, see [Export a document](../how-to/export-a-document.md). For a first walkthrough, see [Edit and export your first document](../tutorials/edit-and-export-your-first-document.md).

## Summary

| Format | Menu item | Extension | Source of the output | Styling | Math | Mermaid | Local images | Remote images | Frontmatter |
|---|---|---|---|---|---|---|---|---|---|
| HTML | **HTML…** | `.html` | Rendered preview | Theme and custom CSS inlined | KaTeX with inlined fonts | Inline SVG | Inlined as `data:` URIs | Placeholder | As set by **YAML frontmatter** |
| PDF | **PDF…** | `.pdf` | Rendered preview, printed | Theme, custom CSS, and print rules | KaTeX | Drawn diagram | As shown in the preview | Not loaded | As set by **YAML frontmatter** |
| Word | **Word (.docx)…** | `.docx` | Separate plain profile | None | TeX source in monospace | Diagram source | Placeholder | Placeholder | Removed |
| OpenDocument | **OpenDocument (.odt)…** | `.odt` | Separate plain profile | None | TeX source in monospace | Diagram source | Placeholder | Placeholder | Removed |

## Common behavior

- Exports act on the focused document window. Each document window runs one export at a time.
- The save panel suggests the document's file name with the new extension, or **Untitled** for a document that has never been saved. It starts in the document's folder.
- Text typed in the source editor is included. For HTML and PDF, an open block edit is committed first.
- When an export finishes with warnings, a sheet titled **Exported *format* with *N* note(s)** lists them, one per line. After 20 lines the rest are summarized as **… and *N* more**. A clean HTML or PDF export shows no sheet.
- When an export fails, an alert titled ***format* export failed** shows the reason.

### HTML and PDF capture

HTML and PDF are produced from the document window's rendered preview.

- If the preview has not finished loading, the alert **HTML export is not ready** or **PDF export is not ready** appears with **The rendered preview is still loading. Try again in a moment.**
- Before capture, the document is rendered on the **Rendered** surface in light appearance, with Mermaid's `default` theme, and Mermaid diagrams and fonts finish loading. The window returns to its previous mode, surface, and appearance afterwards.
- If that render does not finish within 15 seconds, the export fails with **Timed out waiting for the document to render for export.**

## HTML

One standalone `.html` file with no scripts and no external references.

| Property | Value |
|---|---|
| Content | The rendered document. The viewer toolbar, block editor, and source-position attributes are removed. |
| Title | The document's name. |
| Styles | One `<style>` element: `base.css`, `katex.min.css` (only if the document has math), the curated theme, custom CSS, in that order. |
| Print styles | Not included. |
| Fonts | KaTeX fonts embedded as `data:` URIs. |
| Appearance | Follows the light or dark preference of the program that opens the file. Mermaid diagrams are always in the light `default` theme. |
| Content Security Policy | `default-src 'none'; img-src data:; font-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'` |

Custom CSS is changed for export:

| In custom CSS | In the export |
|---|---|
| `@import` rule | Removed. |
| `url()` that is not a `data:` URL | Replaced with `url("data:,")`. Warning: **stylesheet url() not inlined: *target***. |
| `<` | Escaped as `\3c `. |

Images:

| Image | In the export |
|---|---|
| Local raster image (PNG, JPEG, GIF, BMP, TIFF, WebP, HEIC) | Embedded as a `data:` URI. |
| Local or `data:` SVG | Placeholder. |
| Remote (`http:`, `https:`, `ftp:`, `ftps:`, `ws:`, `wss:`, or protocol-relative `//`) | Placeholder. Warning: **remote image not exported: *URL***. |
| Image over 2,000,000 characters as a `data:` URI, or past 8,000,000 characters for the whole document | Placeholder. |
| Local file larger than 2,000,000 bytes, including one that grows past that size while it is read | Placeholder. Warning: **image exceeds size limit**. |
| Local file that does not exist at the note-relative path or, in a vault, at the vault-root path | Placeholder. Warning: **image not found**. |
| Local file that cannot be opened or read, including a symbolic link at the last path component | Placeholder. Warning: **image unreadable**. |
| Local named pipe, device, folder, or other file that is not a regular file | Placeholder. Warning: **image rejected (not-a-file)**. |
| Local file whose real path is outside the allowed folder, or a path whose `..` segments leave it | Placeholder. Warning: **image rejected (escapes-scope)** or **image rejected (parent-escape)**. |

The placeholder text is **[image unavailable: *name*]**, where *name* is the alt text or the file name. Each placeholder adds a warning, written as the reason followed by `: ` and *name*. `srcset` attributes are removed.

Local images are read under the same rules as the live preview, described in [Local files and images](limits-and-security-controls.md#local-files-and-images). Export uses the scope root of the window's preview, fixed when the window opened, so an image outside that scope is a placeholder in the export too. Export reads the current files again and applies the size limits in the table above, with a fresh per-document budget. An image the preview refused only because the window's 64 MiB image budget was used up can still be embedded, and an image the preview showed can still exceed the export limits. In a vault, the vault-root path is tried only when no file exists at the note-relative path. A note-relative file that exists but cannot be read is a final failure, so a file with the same name under the vault root is not used instead.

Mermaid diagrams are embedded as inline SVG:

| In the diagram SVG | In the export |
|---|---|
| `<foreignObject>` elements | Removed. Mermaid draws HTML labels inside them, so those labels are lost. Warning: **Mermaid HTML label removed from exported diagram (foreignObject)**. |
| `on…` event attributes | Removed. |
| `href` and `xlink:href` not starting with `#` or `data:` | Replaced with `#`. |
| `<style>` contents | Cleaned like custom CSS. |

These elements are removed wherever they appear: `script`, `iframe`, `object`, `embed`, `link`, `meta`, `base`, `form`, `frame`, `frameset`.

Before writing, the file is checked for a Content Security Policy, no `<script>`, no `mdpreview-asset:` reference, no `srcset`, and only `data:` image sources. If a check fails, the export fails with **Export blocked by a safety check: *reason***.

A document that has never been saved has no folder, so its local images become placeholders. This stays true after you save it, until you close the window and open the document again.

## PDF

| Property | Value |
|---|---|
| Method | The rendered preview is printed to a PDF file, without showing the print panel. |
| Stylesheet | `print.css` in addition to the theme and custom CSS. |
| Page margins | 2 cm on every side, from `@page`. |
| Colors | Light palette, whatever the system appearance. |
| Hidden | Viewer toolbar, source view, block editor. |
| Kept on one page when they fit | Code blocks, tables, block quotes, figures, images, display math, Mermaid diagrams, the properties table. |
| Headings | Kept with the content that follows. |
| Paragraphs, list items, definition terms and descriptions | At least 3 lines at the top and bottom of a page. |
| Long code lines | Wrapped. |

If printing fails, MD Preview saves a snapshot of the preview as a single long page without page breaks and adds the warning **PDF produced by the fallback snapshot (single page, no pagination): *reason***.

## Word and OpenDocument

Both formats render the document text again with a reduced, plain profile and convert the result with macOS's rich-text converter. They do not use the preview.

After every Word or OpenDocument export, the warnings sheet starts with: **Word/OpenDocument export is best-effort: math becomes its TeX source, Mermaid diagrams become their source text, code loses highlighting, and tables are simplified.**

| Element | Result |
|---|---|
| Feature groups | GFM, Obsidian, and math are always on, with all five math delimiters, whatever the settings. |
| Frontmatter | Removed. |
| Math | The TeX source with its delimiters, in monospace. ` ```math ` fences become code blocks. |
| Mermaid | A paragraph **Mermaid diagram (source)** followed by the diagram source as a code block. |
| Code blocks | Monospace, no highlighting. |
| Tables | Kept, without column alignment. |
| Links | Kept. |
| Images | Only `data:image/…;base64` images that are not SVG, within the same 2,000,000 and 8,000,000 character limits, are kept. Every other image becomes the text **[image: *name*]** and adds a warning. |
| Theme and custom CSS | Not used. |

The plain-profile HTML is checked before the converter runs. If the check fails, the export fails with **Export blocked by the pre-import safety check:** followed by the reasons.

Documents over any of these limits fail with **This document is too large to export as rich text.**

| Limit | Value |
|---|---|
| Size | 4 MiB (4,194,304 bytes) of UTF-8 |
| Line breaks | 60,000 |
| `![` sequences (image references) | 400 |
