# Supported file types

This page lists the files MD Preview opens, previews, reads, and writes, and the system identifiers it registers. Requires macOS 13.0 or later.

## Markdown files

| Extension | Quick Look preview | Opens in the app |
|---|---|---|
| `.md` | Yes | Yes |
| `.markdown` | Yes | Yes |
| `.mdown` | Yes | Yes |
| `.mkd` | Yes | Yes |
| `.mdwn` | Yes | Yes |
| `.mkdn` | Yes | Yes |
| `.markdn` | Yes | Yes |
| `.mdtxt` | Yes | Yes |
| `.mdtext` | Yes | Yes |

`.txt` and `.text` files are not claimed.

## Type identifiers

| Identifier | How MD Preview uses it |
|---|---|
| `net.daringfireball.markdown` | Imported type declaration (not exported). Conforms to `public.plain-text`. Carries the extensions above. |
| `public.markdown` | Listed alongside `net.daringfireball.markdown` for Quick Look and the app's document type. |

### Quick Look extension

| Key | Value |
|---|---|
| Extension point | `com.apple.quicklook.preview` |
| `QLSupportedContentTypes` | `net.daringfireball.markdown`, `public.markdown` |
| `QLSupportsSearchableItems` | `false` |

### App document type

| Key | Value |
|---|---|
| `CFBundleTypeName` | Markdown Document |
| `CFBundleTypeRole` | Editor |
| `LSHandlerRank` | Alternate |
| `LSItemContentTypes` | `net.daringfireball.markdown`, `public.markdown` |
| `NSDocumentClass` | `mdpreview.MarkdownDocument` |

The Alternate rank means MD Preview appears under **Open With** but does not become the default app for Markdown files.

### URL scheme

| Scheme | Role | Use |
|---|---|---|
| `mdpreview` | Viewer | Opens the app from the Quick Look **Open in MD Preview** button. The URL carries no file path. The path is passed through the App Group and must be used within 60 seconds. |

A request from the **Open in MD Preview** button is refused when the previewed file is inside a Quick Look temporary folder: any folder in its path whose name begins with `com.apple.quicklook`, in any letter case. The preview shows the Open With banner instead.

## Bundle identifiers

| Component | Identifier |
|---|---|
| App | `com.openadviser.mdpreview` |
| Quick Look extension | `com.openadviser.mdpreview.PreviewExtension` |
| App Group | `group.com.openadviser.mdpreview` |
| App bundle name | `MD Preview.app` |
| Extension bundle | `MD Preview.app/Contents/PlugIns/PreviewExtension.appex` |

## Text encodings

### Opening in the app

The app picks the first encoding in this list that reproduces the file's bytes exactly. It reads the file this way when it opens it and again on **File › Revert To Saved**.

1. UTF-32 LE, UTF-32 BE, UTF-8, UTF-16 LE, or UTF-16 BE, when the file starts with that encoding's byte order mark. See [Byte order mark and declared encoding](#byte-order-mark-and-declared-encoding).
2. The encoding declared in the file's `com.apple.TextEncoding` extended attribute. See [Declared encoding](#declared-encoding).
3. Only when the file contains a NUL byte: UTF-32 LE, UTF-32 BE, UTF-16 LE, or UTF-16 BE without a byte order mark. See [Wide encodings without a byte order mark](#wide-encodings-without-a-byte-order-mark).
4. UTF-8 without a byte order mark (this covers ASCII).
5. Windows-1252.
6. ISO Latin-1. Every byte sequence is valid in it, so this always succeeds.

### Declared encoding

TextEdit and other Cocoa apps record a file's encoding in the `com.apple.TextEncoding` extended attribute, for example `macintosh;0` or `utf-16le;335544576`. The value is an IANA charset name, a semicolon, and a Core Foundation encoding number. The number is used when it names an encoding the system supports; otherwise the name is used.

| Declared encoding | In step 2 |
|---|---|
| Any encoding | Used only when it reproduces the bytes exactly and the decoded text contains no U+0000. Otherwise ignored. |
| ASCII (`us-ascii`) | Read as UTF-8, so non-ASCII text can be added and saved. Used only when every byte of the file is ASCII; otherwise the declaration is out of date and is ignored. |
| UTF-16 or UTF-32 without a byte order (`utf-16`, `utf-32`) | Ignored. |
| UTF-16 LE, UTF-16 BE, UTF-32 LE, or UTF-32 BE | Used, even when the same bytes are also valid UTF-8. |

### Byte order mark and declared encoding

A byte order mark takes precedence over the attribute. When the attribute declares a different encoding that also reproduces the bytes exactly, the file has two readings:

| Readings | Result |
|---|---|
| The byte order mark's reading contains no U+0000 | The file is shown in the byte order mark's encoding, but cannot be saved. For example, the bytes `EF BB BF 41` declared as UTF-16 LE are shown as UTF-8 `A`. |
| The byte order mark's reading contains U+0000 | The declared encoding is used, and the file can be saved. For example, the bytes `EF BB BF 00 61 00` declared as UTF-16 LE are UTF-16 LE text that happens to start with the bytes of a UTF-8 byte order mark. |

A declared reading whose text contains U+0000 or starts with U+FFFE is not a second reading, so the byte order mark is used as usual.

### Wide encodings without a byte order mark

A file opened through step 3 is shown, but cannot be saved. Without a byte order mark or a declaration, the app cannot be sure of the encoding or byte order, and a wrong guess would write your edits in the wrong byte order. To edit the file, convert it to UTF-8, or to UTF-16 or UTF-32 with a byte order mark, in another app.

Step 3 tries four candidates: UTF-32 LE, UTF-32 BE, UTF-16 LE, and UTF-16 BE. A candidate passes when:

- the file length is a whole number of code units: a multiple of 4 bytes for UTF-32, or of 2 bytes for UTF-16;
- every UTF-32 unit is a valid Unicode scalar value: at most U+10FFFF and not a surrogate;
- decoding and encoding again gives the same bytes;
- the decoded text contains no U+0000.

Text read in the wrong byte order or width is often still valid. For example, `一` (U+4E00) read in the other UTF-16 byte order is `N` (U+004E). When more than one candidate passes, the app ranks them to choose the one to display:

1. The candidate whose text has more tabs, line feeds, carriage returns, and spaces wins. Read in the wrong UTF-16 byte order, these become U+0900, U+0A00, U+0D00, and U+2000.
2. Otherwise, the candidate whose text has fewer unassigned code points, private-use characters, noncharacters, and control characters other than tab, line feed, carriage return, and form feed wins.
3. Otherwise, the first in this order wins: UTF-32 LE, UTF-32 BE, UTF-16 LE, UTF-16 BE.

When exactly one candidate passes and it is UTF-32, it is used even when its text has no whitespace, because it is the only reading of the file as text. For example, `😀😀!` in UTF-32 is shown correctly.

When exactly one candidate passes and it is UTF-16, it is used only when its text contains a tab, line feed, carriage return, or space, or when more NUL bytes sit in the high-byte position than in the other position and at least a quarter of the 2-byte units have a zero high byte (U+0000 to U+00FF). The high byte is the last byte of a unit in little-endian order and the first in big-endian order. Without either sign, the file is more likely binary data with stray NUL bytes, so step 3 rejects it.

A file that contains a NUL byte but is not opened through steps 1 to 3 opens through steps 4 to 6, and cannot be saved either.

### Files without NUL bytes that could be UTF-16 or UTF-32

A UTF-16 or UTF-32 file without a byte order mark and without any NUL byte is recognised only through a declared encoding in step 2. Otherwise it opens through steps 4 to 6. For example, UTF-16 BE `日本語` is the bytes `65 E5 67 2C 8A 9E`, which are also Windows-1252 `eåg,Šž`.

A file that reaches step 5 or 6 without a NUL byte cannot be saved when all of these hold:

- its length is a multiple of 2 bytes;
- it contains no line feed (`0A`) or carriage return (`0D`) byte;
- it decodes exactly, without U+0000, as UTF-16 LE or UTF-16 BE, or, when its length is a multiple of 4 bytes, as UTF-32 LE or UTF-32 BE.

The file is shown in Windows-1252 or ISO Latin-1. Wide text without NUL bytes has no line breaks, because a line feed or carriage return in UTF-16 or UTF-32 includes a NUL byte. A legacy file with a line break is therefore taken as legacy text and can be saved. A short legacy file without a line break, such as Windows-1252 `résumé`, can also match and opens read-only for saving.

A UTF-8 reading (with a UTF-8 byte order mark or without one), a Windows-1252 reading or an ISO Latin-1 reading, when no declared encoding gives a usable reading, cannot be saved either when it contains a control character Markdown text does not use (U+0000, a C0 control other than tab, line feed, form feed or carriage return, DEL, or a C1 control U+0080 to U+009F) and the whole file also decodes exactly in another Unicode encoding (UTF-8, UTF-16 or UTF-32, with or without a byte order mark). For example, UTF-16 BE `明月` is `66 0E 67 08`, which is also UTF-8 `f`, U+000E, `g`, U+0008. This applies even when the file contains a line break: UTF-16 BE `明語上` is `66 0E 8A 9E 4E 0A`, also Windows-1252 `f`, U+000E, `ŠžN` and a line feed. Ordinary text contains none of those characters and stays saveable. The same check applies to UTF-16 and UTF-32 files with a byte order mark, because `FF FE 00 00` starts both UTF-32 LE and UTF-16 LE: such a file that contains these control characters, for example terminal escape codes, is saveable only when its `com.apple.TextEncoding` attribute names its encoding (MD Preview writes the attribute when it saves such a file). Without the attribute it opens read-only for saving; convert it to UTF-8 in another app. A declared `utf-8` does not lift this check for a UTF-8 byte order mark, and a file that starts with a byte order mark but does not decode in that encoding cannot be saved whatever its declared encoding.

A UTF-16 file without NUL bytes whose code units contain a `0A` or `0D` byte and that reads as ordinary text in another encoding, for example one consisting only of `上` (U+4E0A, which is also UTF-8 `N` and a line feed), still opens through steps 4 to 6 and can be saved in the encoding it opened in. Give such a file a byte order mark, or convert it to UTF-8, in another app.

### Saving in the app

A document can be saved when it was opened through one of these:

- A byte order mark (step 1), unless the attribute declares a conflicting encoding. The byte order mark is written back.
- A declared encoding (step 2). The file is saved in that encoding, without a byte order mark.
- UTF-8 without a byte order mark (step 4), for a file with no NUL byte.
- Windows-1252 or ISO Latin-1 (steps 5 and 6), for a file with no NUL byte that does not also read as UTF-16 or UTF-32 (see [Files without NUL bytes that could be UTF-16 or UTF-32](#files-without-nul-bytes-that-could-be-utf-16-or-utf-32)).

New documents are saved as UTF-8 without a byte order mark.

- After a save or autosave, the app writes the `com.apple.TextEncoding` attribute with the encoding it used, when that encoding is not UTF-8 or the file had the attribute when it was opened. A UTF-8 file without the attribute stays without it. The attribute is written to the new file before it replaces the old one. If the location cannot store the attribute, for example some network volumes, the save succeeds only when the bytes read back as the same text, encoding and byte order mark, still saveable, without the attribute (plain UTF-8, for example). Otherwise it fails with **This location can't record which text encoding the file uses**, and the file on disk is not changed. Save a copy to a folder on your Mac's disk instead.
- If the text contains characters the file's encoding cannot represent, the save fails with **The document couldn't be saved in its original text encoding, *encoding name*.** The file on disk is not changed.
- Every save is checked before it is written. The new bytes, together with the attribute the save writes, are read back through the steps in [Opening in the app](#opening-in-the-app). The save fails with the same message unless they read back as the same text, in the same encoding, with the same byte order mark, and still saveable. Text that is only composed or decomposed differently counts as the same. For example:
  - `〜` (U+301C WAVE DASH) saved as Shift JIS reads back as `～` (U+FF5E FULLWIDTH TILDE).
  - `ï»¿A` saved as Windows-1252 is the bytes `EF BB BF 41`, which read back as a UTF-8 byte order mark followed by `A`.
  - Text containing U+0000 saved as UTF-16 LE without a byte order mark (a file opened through its declared encoding) does not read back as saveable UTF-16 LE, because a declared encoding is used only when its text contains no U+0000.
- These documents cannot be saved: a file whose byte order mark conflicts with its declared encoding, a file opened through step 3, a file that contains a NUL byte and was opened through steps 4 to 6, and a file without NUL bytes that could also be UTF-16 or UTF-32. Every save and autosave fails with **The document couldn't be saved because its text encoding couldn't be determined.** The file on disk is not changed.
- Such a document opens with editing turned off. Choosing **Edit** leaves the window in **Reading** and shows the notice **Changes to this document can't be saved because its text encoding couldn't be determined: saving could mix text encodings in one file. To edit it, convert the file to UTF-8 in another app, then open it again.** The same text is the **Edit** segment's tooltip. Reading, **Source**, and export still work.

### Quick Look

Quick Look always reads files as UTF-8. A UTF-8 byte order mark is removed. Invalid byte sequences are shown as the replacement character (U+FFFD). Files in other encodings can therefore show replacement characters in Quick Look.

## Line endings

The document buffer counts LF (`\n`) and CRLF (`\r\n`) as line breaks.
Files containing a lone CR (`\r`) can only be edited in **Source**.
Changed blocks use CRLF if more than half of the line breaks were CRLF when
the file opened. Otherwise they use LF. Lines outside the edited block keep
their original bytes.

## Local images

Local images are identified by their content, not their file extension.

| Format | Detected by | Preview | HTML export | Word and OpenDocument export |
|---|---|---|---|---|
| PNG | File signature | Yes | Inlined | Placeholder |
| JPEG | File signature | Yes | Inlined | Placeholder |
| GIF | File signature | Yes | Inlined | Placeholder |
| BMP | File signature | Yes | Inlined | Placeholder |
| TIFF | File signature | Yes | Inlined | Placeholder |
| WebP | File signature | Yes | Inlined | Placeholder |
| HEIC and HEIF | `ftyp` brand `heic`, `heix`, `heif`, `mif1`, or `msf1` | Yes | Inlined | Placeholder |
| SVG | Text starting with `<svg`, or `<?xml` followed by `<svg` | Yes, as an image only | Placeholder | Placeholder |
| AVIF, ICO, others | Not detected | No | Placeholder | Placeholder |

Only `data:image/…;base64` images that are not SVG survive Word and OpenDocument export. Path rules and size limits are in [Limits and security controls](limits-and-security-controls.md#local-files-and-images). For a task guide, see [Include images and local files](../how-to/include-images-and-local-files.md).

## Export file types

| Format | Extension | Type identifier |
|---|---|---|
| HTML | `.html` | `public.html` |
| PDF | `.pdf` | `com.adobe.pdf` |
| Word | `.docx` | `org.openxmlformats.wordprocessingml.document` |
| OpenDocument text | `.odt` | `org.oasis-open.opendocument.text` |

See [Export formats](export-formats.md).
