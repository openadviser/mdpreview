# Export a document

This guide exports a Markdown document from MD Preview as HTML, PDF, Word
(`.docx`), or OpenDocument (`.odt`).

Export is available only in the app. Quick Look previews cannot export.

## Export

1. Open the document in MD Preview (**File › Open…**, ⌘O, or **Open With ›
   MD Preview** in Finder).
2. Choose **File › Export**, then one of:
   - **HTML…**
   - **PDF…**
   - **Word (.docx)…**
   - **OpenDocument (.odt)…**
3. In the save dialog, choose a name and location, then click **Save**.

The save dialog starts in the document's folder with the document's name and
the format's extension.

You can export from any view and mode. For HTML and PDF, MD Preview renders the
document again in the rendered view with the light appearance, captures it,
and then returns the window to the view you were using. Edits you have typed
but not yet saved are included.

Only one export runs at a time. If you start a second export while one is in
progress, the Mac beeps and nothing else happens.

## Read the export notes

When an export loses something, a dialog titled **Exported <format> with N
notes** lists each item, such as an image that could not be included. It lists
up to 20 notes and summarizes the rest as **… and N more**. A clean HTML or PDF
export shows no dialog.

If an export fails, a dialog titled **<format> export failed** explains why.

## Choose a format

| You want | Use |
|---|---|
| A single file that opens in any browser, offline, with math, diagrams, and images | HTML |
| Paginated output for printing or sharing | PDF |
| A file to keep editing in Word, Pages, or LibreOffice | Word or OpenDocument, and expect formatting losses |

For the full list of what each format keeps and drops, see the
[Export formats reference](../reference/export-formats.md).

## Fix HTML export problems

- **The alert says HTML export is not ready.** The preview is still loading.
  Wait a moment and export again. The same applies to PDF.
- **Flowchart labels are missing.** HTML export removes the HTML labels that
  Mermaid draws in flowcharts. The notes list **Mermaid HTML label removed from
  exported diagram (foreignObject)**. Export to PDF if you need the diagram
  text.
- **An image is replaced by [image unavailable: name].** Check the note for the
  image, then:
  - For a remote image, download it next to the document and link the local
    file.
  - For an SVG image, convert it to PNG, or export to PDF.
  - For a large image, use a raster file under about 1.5 MB.
  - For a local image noted as **image unreadable** or **image rejected**,
    replace a symbolic link with the file itself, make sure you can read the
    file, and keep it inside the document's folder or vault. Export reads local
    images under the same rules as the preview; see
    [Include images and local files](include-images-and-local-files.md#avoid-paths-that-are-always-refused).
  - For a new document, save it, close its window, and open it again. A window
    keeps the image folder it had when it opened, and a document that had
    never been saved had none, so its local images cannot be embedded.
- **A note says stylesheet url() not inlined.** Your custom CSS points to a
  file or URL. Replace it with a `data:` URL, or remove it. `@import` rules are
  removed without a note, so copy the imported rules into your custom CSS
  instead.

## Fix PDF export problems

- **The notes say PDF produced by the fallback snapshot.** Printing failed, so
  the PDF is one long page with no page breaks. Export again if you need
  pagination.

## Fix Word and OpenDocument export problems

Word and OpenDocument exports are best-effort. Every export shows a note that
math, Mermaid diagrams, code highlighting, and tables are simplified. Export to
HTML or PDF when you need the rendered look.

- **Images appear as [image: name].** These formats keep only images written
  inline as non-SVG `data:image/...;base64,` URLs. Export to HTML or PDF to keep
  local images.
- **The export fails with This document is too large to export as rich text.**
  The document is over 4 MiB, 60,000 lines, or 400 image references. Split it
  into smaller files and export each one.

## Related

- [Export formats reference](../reference/export-formats.md)
- [Customize the appearance of previews](customize-appearance.md)
- [Include images and local files](include-images-and-local-files.md)
- [Write math and diagrams](write-math-and-diagrams.md)
- [Edit and export your first document](../tutorials/edit-and-export-your-first-document.md)
