# Customize the appearance of previews

This guide changes how rendered Markdown looks in Quick Look, in document
windows, and in HTML and PDF exports. You can pick a bundled theme, add your
own CSS on top of it, choose how YAML frontmatter appears, and choose whether
files open rendered or as source.

The theme and custom CSS are in the **Theme** tab of the MD Preview window. The
frontmatter and default view settings are in the **General** tab. Each tab
includes a **Live preview** pane that updates as you change settings.

## Choose a theme

1. Open MD Preview and select the **Theme** tab.
2. Under **Theme**, set **Curated theme** to one of:
   - **GitHub**: the default, styled after GitHub's Markdown rendering.
   - **Classic Typeset**: a serif, book-like layout with a narrower text column.

Both themes have light and dark variants. The preview follows the macOS
appearance (**System Settings › Appearance**).

## Add custom CSS

1. In the **Theme** tab, type your CSS into the **Custom CSS** editor.
2. Watch the **Live preview** pane to check the result.

MD Preview saves every change immediately. Custom CSS loads after the theme, so
your rules override the theme's rules of the same specificity. CSS that the
browser engine cannot parse is ignored; it does not stop the preview from
rendering.

### Change sizes, fonts, and colors with variables

The themes are built on CSS custom properties. Override a variable to change
every element that uses it:

```css
:root {
  --md-font-size: 17px;
  --md-max-width: 900px;
  --md-font-body: "Avenir Next", sans-serif;
  --md-link: #b31d28;
}
```

The example changes these variables:

| Variable | Controls |
|---|---|
| `--md-font-size` | Base font size |
| `--md-max-width` | Maximum width of the text column |
| `--md-font-body` | Body text font family |
| `--md-link` | Link color |

For the full list of variables, see the
[Settings reference](../reference/settings.md#css-custom-properties).

Use fonts that are installed on your Mac. The preview cannot download web
fonts.

### Set different colors for light and dark mode

A rule on `:root` applies in both modes. To set a dark-mode value, add a rule
for `.appearance-dark` after it:

```css
:root {
  --md-link: #b31d28;
}

.appearance-dark {
  --md-link: #ff8182;
}
```

MD Preview adds the `appearance-light` or `appearance-dark` class to the page to
match the macOS appearance.

### Style specific elements

The rendered document is inside an element with the class `markdown-body`.
Prefix your selectors with it to target the rendered document and leave the
**Source** view alone:

```css
.markdown-body h1,
.markdown-body h2 {
  border-bottom: none;
}

.markdown-body blockquote {
  font-style: italic;
}

.markdown-body .callout-warning {
  --md-callout-accent: #9a6700;
}
```

Callouts get a class named after their type, such as `callout-note` or
`callout-warning`. See [Use Obsidian syntax](use-obsidian-syntax.md).

### What custom CSS cannot do

The preview runs with a strict content security policy and no network access:

- `@import` and `url()` that point to remote addresses are blocked.
- `url()` with a `data:` image works in the preview.
- Remote fonts do not load.

## Choose how YAML frontmatter appears

1. Open MD Preview and select the **General** tab.
2. Under **Frontmatter**, set **YAML frontmatter** to one of:
   - **Properties table**: the default. Shows the frontmatter as a table.
   - **Show raw**: shows the frontmatter block as written.
   - **Hidden**: leaves the frontmatter out.

The setting applies to the rendered view in Quick Look and in document
windows, and to HTML and PDF exports. The **Source** view always shows the
frontmatter as written. Word and OpenDocument exports always leave it out.

## Choose whether files open rendered or as source

1. Open MD Preview and select the **General** tab.
2. Under **Default reading surface**, set **Open new previews in** to
   **Rendered** or **Source**.

Document windows always open in **Reading** mode on this surface.

Quick Look uses this setting until you click **Rendered** or **Source** in a
preview's toolbar. After that, Quick Look opens every file on the surface you
chose last. To change it, click the other button in any Quick Look preview.
**Reset All Settings to Defaults** does not clear this choice.

## Know where your styles apply

| Place | Theme and custom CSS |
|---|---|
| Quick Look | Applied on the next preview. |
| Document windows | Applied when the document's preview loads. If an open window does not show a change, close and reopen the document. |
| HTML export | Theme and custom CSS are copied into the file. `@import` is removed without a note. Any `url()` that is not a `data:` URL is replaced, and the export dialog lists it. |
| PDF export | Printed with the light palette, whatever the macOS appearance. Your custom CSS applies. |
| Word and OpenDocument export | Not used. These formats carry no theme styling. |

See [Export a document](export-a-document.md) for each format.

## Reset the appearance

In the **Theme** tab, click **Reset Theme & Custom CSS**. This restores the
**GitHub** theme and clears the **Custom CSS** editor. Other settings stay as
they are.

To reset every setting, go to the **General** tab and click
**Reset All Settings to Defaults**.

## Related

- [Settings reference](../reference/settings.md)
- [Limits and security controls](../reference/limits-and-security-controls.md)
- [Rendering pipeline](../explanation/rendering-pipeline.md)
