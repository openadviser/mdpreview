# Include images and local files

This guide shows how to reference images so that they appear in Quick Look, in
the app, and in exports, and how to fix images that do not appear.

MD Preview loads images only from your Mac, and only from inside the
document's folder or Obsidian vault. It never downloads remote images.

## Reference an image next to the document

Put the image in the same folder as the Markdown file, or in a folder below it,
and use a relative path:

```markdown
![Build output](screenshot.png)
![Architecture](images/architecture.png)
![Logo](./assets/logo.png)
```

A leading `./` is optional.

Reference-style images work too:

```markdown
![Architecture][arch]

[arch]: images/architecture.png
```

With the Obsidian features on, image embeds also work:

```markdown
![[images/architecture.png]]
```

See [Use Obsidian syntax](use-obsidian-syntax.md) for sizing embeds.

## Reference a file name with spaces

Wrap the path in angle brackets, or encode each space as `%20`:

```markdown
![Chart](<monthly report/chart 1.png>)
![Chart](monthly%20report/chart%201.png)
```

## Know which folder paths start from

Paths start from the document's own folder. A path may use `..` to go up a
folder, as long as it stays inside the area MD Preview may read:

| Where the document is | Area MD Preview may read | If the file is not found from the document's folder |
|---|---|---|
| Not in an Obsidian vault | The document's folder and the folders below it | The image does not load |
| In an Obsidian vault | The whole vault (the folder that contains `.obsidian`) | The same path is tried from the vault root |

MD Preview treats a folder as a vault root when it contains a `.obsidian`
folder and is the document's folder or one of its 8 nearest parent folders,
stopping at your home folder.

For example, a note at `Vault/Notes/today.md` can show:

- `Vault/Notes/photo.png` as `photo.png`;
- `Vault/Assets/chart.png` as `../Assets/chart.png`, or as `Assets/chart.png`
  through the vault-root fallback.

If a file with the same path exists both next to the note and under the vault
root, the one next to the note is shown. The vault root is tried only when
nothing exists at the path next to the note. If the file next to the note exists
but cannot be read, for example because of its permissions or because it is a
symbolic link, the image does not load, and the file under the vault root is not
used instead. Fix or remove the file next to the note.

## Avoid paths that are always refused

MD Preview refuses an image path when it:

- starts with `/` (absolute path) or `~` (home folder);
- uses `..` to leave the document's folder, or the vault when the document is
  in one;
- ends at a symbolic link;
- points to something that is not a regular file, such as a folder or a named
  pipe;
- resolves, through a linked folder, to a location outside the document's
  folder or vault.

Move or copy the image into the document's folder, or into the vault, instead.

## Use a supported image format

MD Preview identifies images by their content, not by their extension. These
formats display:

- PNG
- JPEG
- GIF
- BMP
- TIFF
- WebP
- HEIC and HEIF
- SVG (shown as an image; scripts inside the SVG do not run)

AVIF and ICO files do not display.

## Stay within the size limits

| Limit | Value |
|---|---|
| One image file | 16 MiB |
| All images loaded by one Quick Look preview, or by one document window while it is open | 64 MiB |

Images over a limit do not load. A document window counts every image file it
reads while it stays open, not only the images in the current version of the
document. If local images stop loading after a long editing session, close the
window and open the document again.

## Embed an image in the document itself

You can write an image as a `data:` URL:

```markdown
![Dot](data:image/png;base64,iVBORw0KGgo...)
```

- Only `data:image/...;base64,` URLs are accepted. The Markdown parser accepts
  PNG, JPEG, GIF, and WebP data URLs in image syntax.
- Each `data:` URL can be up to 2,000,000 characters, and all of them together
  up to 8,000,000 characters per document. A `data:` URL over these limits, or
  one that is not a base64 image, is replaced by **[image too large]**.

## Know what does not work

- **Remote images.** `http://`, `https://`, and `//` image URLs are never
  loaded. Download the image and reference the local copy.
- **HTML `<img>` tags.** Raw HTML is shown as text, so `<img src="...">` does
  not display an image. Use Markdown image syntax.
- **Quick Look builds without file access.** A local build installed with
  `scripts/dev-sign-install.sh Debug` cannot read files next to the document in
  Quick Look. Images still work in the app. See
  [Sign and install a local build](sign-and-install-a-local-build.md).

A local image that cannot be loaded shows as a broken image.

## Check how images export

| Format | Local images | Remote images | SVG files |
|---|---|---|---|
| HTML | Embedded as `data:` URLs, up to 2,000,000 characters each and 8,000,000 per document | **[image unavailable: name]** placeholder | Placeholder |
| PDF | As shown on screen | Not shown | As shown on screen |
| Word, OpenDocument | `[image: name]` text | `[image: name]` text | `[image: name]` text |

HTML export uses the folder or vault the window's preview chose when it
opened, so an image outside that folder or vault is a placeholder in the export
too. If you add a `.obsidian` folder or save a new document, close the window
and open the document again before you export.

Export reads each image file again when you export and applies the size limits
in the table above, not the preview's limits. An image the preview skipped
because the window had used up its image budget can still be embedded, and a
large image that shows in the app can become a placeholder. The export notes
say why an image was left out, for example **image unreadable** or
**image not found**.

See [Export a document](export-a-document.md).

## Related

- [Limits and security controls](../reference/limits-and-security-controls.md)
- [Markdown syntax reference](../reference/markdown-syntax.md)
- [Security and privacy model](../explanation/security-and-privacy-model.md)
