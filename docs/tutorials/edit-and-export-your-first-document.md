# Edit and export your first document

In this tutorial you open a Markdown file in the MD Preview app, change it in
two different ways, undo a change, save the file, and export it as a PDF and as
a web page.

It takes about fifteen minutes.

## Before you start

Complete [Getting started with MD Preview](getting-started.md) first. You need:

- MD Preview installed in `/Applications` and launched at least once.
- The Quick Look extension turned on.
- The `~/mdpreview-tutorial` folder. The commands below create it if it is
  missing.

## Step 1: Create the document

Open **Terminal** and run:

````sh
mkdir -p ~/mdpreview-tutorial
cat > ~/mdpreview-tutorial/trip-notes.md <<'EOF'
# Weekend trip

We leave on Saturday morning and come back on Sunday evening.

## Packing list

- Rain jacket
- Water bottle
- Phone charger

## Before we leave

```bash
echo "Check the weather forecast"
```
EOF
open ~/mdpreview-tutorial
````

A Finder window opens. It now contains `trip-notes.md`.

## Step 2: Open the document in MD Preview

1. In Finder, right-click (or Control-click) `trip-notes.md`.
2. Choose **Open With › MD Preview**.

A document window opens for `trip-notes.md`. It shows the rendered document:
a large **Weekend trip** heading, a sentence, a packing list with three items,
and a colored code block.

Look at the two controls above the document:

- **Reading** | **Edit**: **Reading** is selected.
- **Rendered** | **Source**: **Rendered** is selected.

In **Reading** mode the document cannot change. Click the heading to check:
nothing happens.

## Step 3: Turn on editing

Click **Edit** in the left control. You can also choose **View › Toggle
Editing** or press ⇧⌘E.

The document looks the same, but now you can click a part of it to change it.

## Step 4: Edit a block in place

Each heading, paragraph, list item, and code block is a separate block that
you can edit.

1. Click the **Weekend trip** heading.

   The heading turns into its Markdown source, `# Weekend trip`, with the text
   cursor where you clicked.

2. Change the text so it reads:

   ```markdown
   # Weekend trip to the lake
   ```

3. Press ⌘↩ (Command-Return).

The editor closes and the heading now reads **Weekend trip to the lake**.

Clicking anywhere outside the block also applies your change to the block, the
same as ⌘↩.

## Step 5: Cancel an edit

Sometimes you start a change and want to drop it.

1. Click the sentence under the heading.
2. Type a few words.
3. Press **Escape**.

The editor closes and the sentence is back the way it was. **Escape** throws
away the change to the block you were editing.

## Step 6: Undo and redo

1. Choose **Edit › Undo Edit Block** or press ⌘Z.

   The heading changes back to **Weekend trip**. The whole block edit from
   Step 4 is undone in one step.

2. Choose **Edit › Redo Edit Block** or press ⇧⌘Z.

   The heading reads **Weekend trip to the lake** again.

## Step 7: Edit the raw Markdown

You can also edit the whole file as plain text.

1. Click **Source** in the right control, or press ⌘2.

   The window shows the full Markdown text of the file in a plain-text editor.
   You are still in **Edit** mode, so you can type in it.

2. Click at the end of the line `- Phone charger` and press Return.
3. Type:

   ```markdown
   - Sunglasses
   ```

4. Click **Rendered** in the right control, or press ⌘1.

The packing list now has four items. The last one is **Sunglasses**.

## Step 8: Save the document

MD Preview saves your changes to the file automatically, and closing the
window does not ask you to save. You can also save at any moment.

1. Choose **File › Save…** or press ⌘S.
2. Close the document window: choose **File › Close** or press ⌘W.
3. In Finder, select `trip-notes.md` and press **Space**.

Quick Look shows the saved file. The heading reads **Weekend trip to the
lake** and the packing list ends with **Sunglasses**. Press **Space** again to
close Quick Look.

## Step 9: Open the document again

Open `trip-notes.md` in MD Preview again: right-click it in Finder and choose
**Open With › MD Preview**.

The window opens in **Reading** mode and shows your changes.

## Step 10: Export a PDF

1. Choose **File › Export › PDF…**.

   A save dialog opens. The file name is `trip-notes.pdf` and the folder is
   `mdpreview-tutorial`, next to your Markdown file.

2. Click **Save**.

3. In Finder, select `trip-notes.pdf` and press **Space**.

Quick Look shows the PDF. It has the same heading, list, and code block as the
rendered document, on a white page with margins.

## Step 11: Export a web page

1. In MD Preview, choose **File › Export › HTML…**.

   The save dialog suggests `trip-notes.html` in the same folder.

2. Click **Save**.

   If MD Preview has notes about the export, it shows them in a sheet. Read
   them and click **OK**.

3. In Finder, double-click `trip-notes.html`.

Your web browser opens the page. It shows the document styled with your MD
Preview theme, and the code block keeps its colors. The file holds everything it
needs, so you can send it to someone or open it without a network connection.

## What you did

- You opened a Markdown file in the MD Preview app.
- You switched from **Reading** to **Edit** mode.
- You edited a heading in place and confirmed it with ⌘↩.
- You cancelled an edit with **Escape**.
- You undid and redid a change with ⌘Z and ⇧⌘Z.
- You edited the raw Markdown in the **Source** view.
- You saw that MD Preview saves changes to the file on its own.
- You exported the document as a PDF and as an HTML page.

You can delete the `~/mdpreview-tutorial` folder now, or keep it to try more
things.

## Next steps

- To export to Word or OpenDocument, and to see what each format keeps, read
  [Export a document](../how-to/export-a-document.md) and the
  [export formats reference](../reference/export-formats.md).
- To add formulas and diagrams to your notes, see
  [Write math and diagrams](../how-to/write-math-and-diagrams.md).
- To show images stored next to your Markdown file, see
  [Include images and local files](../how-to/include-images-and-local-files.md).
- For every menu command and shortcut, see
  [Menus and keyboard shortcuts](../reference/menus-and-keyboard-shortcuts.md).
- To learn which blocks can be edited in place, how undo and autosave work, and
  how MD Preview keeps your file's text encoding, read
  [The editing model](../explanation/editing-model.md).
