# Edit a document

This guide changes a Markdown file in the MD Preview app. You can edit one
block at a time in the rendered document, or edit the whole source. Quick Look
previews are read-only, so all editing happens in the app.

## Open the document in the app

Use one of these:

- In MD Preview, choose **File › Open…** (⌘O) and pick the file.
- In Finder, Control-click the file and choose **Open With › MD Preview**.
- In a Quick Look preview, click **Open in MD Preview**.

The document window opens in **Reading** mode.

## Switch to editing

Click **Edit** in the left segmented control at the top of the window, or
choose **View › Toggle Editing** (⇧⌘E). Choose it again to go back to
**Reading**. If the window stays in **Reading** and shows a notice about the
text encoding, see
[Edit a file whose encoding is uncertain](#edit-a-file-whose-encoding-is-uncertain).

The right segmented control picks what you edit:

- **Rendered** (⌘1): edit one block at a time in the rendered document.
- **Source** (⌘2): edit the whole file as plain text.

You can switch between **Rendered** and **Source** at any time. Both edit the
same file.

## Edit a block in the rendered document

1. Make sure **Edit** and **Rendered** are selected.
2. Click a paragraph, heading, block quote, list item, table, horizontal rule,
   or fenced code block. A text area opens with that block's Markdown source.
3. Change the text.
4. Press ⌘↩ to commit the change, or press Escape to cancel it.

Clicking another block, or moving focus out of the text area, also commits the
change. Inside the text area, Tab inserts two spaces and ⇧Tab removes two
leading spaces from the current line.

To follow a link inside an editable block, ⌘-click it. A plain click opens the
block editor.

Use the **Source** surface for these, because they cannot be opened as a
block:

- callouts
- `$$` and `\[` display math
- definition lists and footnote definitions
- the properties table made from YAML frontmatter
- files containing a carriage return (CR) without a following line feed (LF).
  Standard Windows line endings (CRLF) work in both editors.
- any block in a document larger than 256,000 bytes (VoiceOver announces
  **This document is too large to edit blocks in place. Switch to Source to
  work with the text.**). The source editor can edit a file up to 4 MiB; a
  larger file opens there read-only.

## Edit the whole source

1. Make sure **Edit** and **Source** are selected.
2. Type in the editor. Smart quotes, smart dashes, text replacement, and
   autocorrection are off, so Markdown syntax stays as you type it.

A file larger than 4 MB opens read-only in the source editor, with the notice
**This document is larger than 4 MB, so the source editor is read-only.** To
change a file that large, use another text editor.

## Undo a change

Choose **Edit › Undo** or press ⌘Z. Block edits and source typing share one
undo history, so ⌘Z steps back through both in the order you made them. Each
committed block edit is one step, named **Edit Block**. Typing in the source
editor is grouped into one step until you pause for a second or switch
surface.

## Save your changes

MD Preview saves changes to the file automatically, in place. Closing the
window or quitting the app also finishes an open block edit. If the window
stays open with a save error, check the text, save again and retry closing.

To save at once, choose **File › Save…** or press ⌘S. If a block edit is still
open, the save includes it. The save waits up to 1.5 seconds for the app to
confirm that edit. If the edit is not confirmed, the save fails, the file on
disk is not changed, and the document stays unsaved:

| The save fails with | Because | Do this |
|---|---|---|
| **The document couldn't be saved because a block edit was still being applied.** | The edit was not confirmed within 1.5 seconds. | Save again. |
| **The document couldn't be saved because your last block edit couldn't be applied.** | The edit no longer matched the document and was discarded. The block shows the document's current text. | Make the edit again, then save. |
| **The document couldn't be saved because the editor didn't confirm your last block edit.** | The app could not ask the editor about the edit. | Save again in a moment. |
| **The document couldn't be saved because a save is already in progress.** | You pressed ⌘S again while an earlier save was still waiting for the editor. | Wait for that save to finish, then save again if needed. |

To go back to the last saved version, choose **File › Revert To Saved** and
confirm.

To make a copy, choose **File › Duplicate** or press ⇧⌘S. The copy opens in a
new, untitled window; press ⌘S there to choose where to save it. A block edit
that is still open is finished first, so the copy includes it. If that edit is
still being applied after 1.5 seconds, could not be applied, or was not
confirmed by the editor, no copy is made and an alert explains why. Make or
finish the edit, then duplicate again. While a duplicate is waiting for the
edit, pressing ⇧⌘S again only beeps.

A file keeps the text encoding it had when you opened it. Files in UTF-16 or
UTF-32 with a byte-order mark, Windows-1252, ISO Latin-1, or another encoding
that TextEdit or another Mac app recorded with the file are saved back in that
encoding. MD Preview records the encoding with the file when it saves, so the
file opens the same way next time. Some files can be read but not saved,
because MD Preview cannot be sure of their encoding; see
[Edit a file whose encoding is uncertain](#edit-a-file-whose-encoding-is-uncertain).

If you add a character that the file's encoding cannot represent, for example
an emoji in a Windows-1252 file, the save fails with the error **The document
couldn't be saved in its original text encoding**, followed by the encoding
name. The same happens when a character would be saved as a different one,
for example `〜` in a Shift JIS file, or when the saved file would open as
different text next time, for example a Windows-1252 file that starts with
`ï»¿`. The file on disk is not changed. Remove those characters, and the next
save succeeds.

## Edit a file whose encoding is uncertain

If MD Preview cannot be sure of a file's encoding, the document opens with
editing turned off. Choosing **Edit** leaves the window in **Reading** and shows
the notice **Changes to this document can't be saved because its text encoding
couldn't be determined: saving could mix text encodings in one file. To edit
it, convert the file to UTF-8 in another app, then open it again.**

This happens when the file:

- is UTF-16 or UTF-32 without a byte-order mark or a recorded encoding;
- contains NUL bytes in an encoding MD Preview could not identify;
- has no NUL bytes or line breaks and could be read either as UTF-16 or UTF-32
  or as a Western encoding such as Windows-1252;
- starts with a byte-order mark that disagrees with the encoding another app
  recorded with the file.

You can still read the file, switch between **Rendered** and **Source**, and
export it. To edit it:

1. In a text editor that lets you choose the encoding to open and save a file
   with, open the file in its real encoding and save it as UTF-8.
2. Open it again in MD Preview.

For the exact rules, see
[Text encodings](../reference/supported-file-types.md#text-encodings).

## Related

- [Menus and keyboard shortcuts](../reference/menus-and-keyboard-shortcuts.md)
- [Editing model](../explanation/editing-model.md)
- [Edit and export your first document](../tutorials/edit-and-export-your-first-document.md)
- [Export a document](export-a-document.md)
