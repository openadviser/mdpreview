# Menus and keyboard shortcuts

This page lists the commands, controls, and keys that MD Preview defines. Standard macOS menu items that the system supplies are not listed.

For how editing works, see [Editing model](../explanation/editing-model.md). For a guided first edit, see [Edit and export your first document](../tutorials/edit-and-export-your-first-document.md).

## App menus

| Menu | Item | Shortcut | Action |
|---|---|---|---|
| File | **Open…** | ⌘O | Shows the open panel. The chosen file opens in a document window. |
| File | **Export** › **HTML…** | none | Exports the front document as self-contained HTML. |
| File | **Export** › **PDF…** | none | Exports the front document as PDF. |
| File | **Export** › **Word (.docx)…** | none | Exports the front document as Word. |
| File | **Export** › **OpenDocument (.odt)…** | none | Exports the front document as OpenDocument text. |
| File | **Save…** | ⌘S | Saves the front document to its file. An untitled document, such as one made with **Duplicate**, shows a save panel first. |
| File | **Duplicate** | ⇧⌘S | Opens a copy of the front document in a new, untitled window. |
| File | **Revert To Saved** | none | After you confirm, returns the front document to its last saved version. |
| View | **Toggle Editing** | ⇧⌘E | Switches the front document between **Reading** and **Edit**. A document that cannot be saved because of its text encoding stays in **Reading**; see [Document window](#document-window). |
| View | **Rendered** | ⌘1 | Shows the rendered document. |
| View | **Source** | ⌘2 | Shows the Markdown source. |

- **Open…** and **Export** appear in the File menu after the standard New items.
- **Save…**, **Duplicate**, and **Revert To Saved** appear in the File menu after **Close**.
- **Toggle Editing**, **Rendered**, and **Source** appear in the View menu before the standard toolbar items.
- The View commands, the **Export** items, and the save commands act on the focused document window. With no document window focused, or when the command does not apply (for example **Revert To Saved** on a document that has never been saved), the command beeps.
- Documents also save automatically. **Save…** and **Duplicate** first finish a block edit that is still open, as described in [Editing model](../explanation/editing-model.md#saving).
- Each document window runs one export at a time. Choosing **Export** in a window whose export or save panel is still open beeps.

Export details are in [Export formats](export-formats.md).

## Document window

The bar at the top of each document window has two segmented controls.

| Position | Segments | Accessibility label |
|---|---|---|
| Left | **Reading**, **Edit** | Reading or editing mode |
| Right | **Rendered**, **Source** | Rendered or source view |

The four combinations:

| Mode | Surface | What you see | Editable |
|---|---|---|---|
| **Reading** | **Rendered** | Rendered document | No |
| **Reading** | **Source** | Highlighted Markdown source | No |
| **Edit** | **Rendered** | Rendered document | Yes, one block at a time |
| **Edit** | **Source** | Native plain-text editor with the whole file | Yes |

Document windows open in **Reading** mode on the surface set by **Open new previews in**. Default size is 860 × 720 points; minimum size is 480 × 320 points.

A document whose text encoding MD Preview cannot determine with certainty cannot be saved, so it cannot enter **Edit**:

| Situation | Result |
|---|---|
| Click **Edit**, or choose **View › Toggle Editing** | The window stays in **Reading**. A notice above the document reads **Changes to this document can't be saved because its text encoding couldn't be determined: saving could mix text encodings in one file. To edit it, convert the file to UTF-8 in another app, then open it again.** |
| Hover over **Edit** | The tooltip shows the same text. |
| **File › Revert To Saved** reloads a file that can no longer be saved while the window is in **Edit** | The window returns to **Reading** and shows the notice. |

**Rendered**, **Source**, and the **Export** items still work. Which files this applies to is listed in [Supported file types](supported-file-types.md#saving-in-the-app).

## Block editor

Available in **Edit** mode on the **Rendered** surface.

| Action | Result |
|---|---|
| Click a paragraph, heading, block quote, list item, table, horizontal rule, or fenced code block (including ` ```mermaid ` and ` ```math ` fences) | Opens a text area with that block's Markdown source. |
| Click a link inside an editable block | Opens the block editor. |
| ⌘-click a link | Follows the link. |
| Click another block while editing | Commits the current block, then opens the new one. |

Keys inside the block editor:

| Key | Action |
|---|---|
| ⌘↩ | Commit the edit. |
| Escape | Cancel the edit. The block returns to its previous text. |
| Tab | Insert two spaces. |
| ⇧Tab | Remove two leading spaces from the current line. |

- Moving focus out of the text area commits the edit.
- While an input method is composing text, Escape, ⌘↩, Tab, and ⇧Tab go to the input method.
- Spelling checking is off inside fenced code blocks and on elsewhere.
- Each committed block edit is one undo step, named **Edit Block**.
- Callouts, `$$` and `\[` display math blocks, definition lists, footnote definitions, and the properties table cannot be opened in the block editor. List items inside a callout can.
- A block quote opens as one block, except list items inside it, which open individually.
- In a document larger than 256,000 bytes of UTF-8, blocks cannot be opened in the block editor. Use the **Source** surface, which can edit a file up to 4 MiB and shows a larger file read-only. Clicking a block shows no visible message; VoiceOver announces **This document is too large to edit blocks in place. Switch to Source to work with the text.**

## Source editor

Available in **Edit** mode on the **Source** surface.

| Property | Value |
|---|---|
| Font | System monospaced, 13 pt |
| Find bar | Enabled |
| Smart quotes, smart dashes, text replacement, autocorrection, continuous spelling checking | Off |
| Undo grouping | Typing is grouped into one undo step until a 1-second pause, loss of focus, a surface switch, undo or redo, or a block edit. |
| Read-only threshold | Files larger than 4 MiB (4,194,304 bytes) open read-only with the notice **This document is larger than 4 MB, so the source editor is read-only.** |

## Quick Look

Quick Look previews are read-only. The toolbar at the top of the preview has three buttons.

| Button | Action |
|---|---|
| **Rendered** | Shows the rendered document. Remembered for the next preview. |
| **Source** | Shows the highlighted Markdown source. Remembered for the next preview. |
| **Open in MD Preview** | Asks MD Preview to open the file in a document window. |

If the app cannot be opened from the preview, or the preview is of a temporary copy, a banner appears at the top: **To edit, open the file with MD Preview (right-click → Open With)**. The banner has a close button with the accessibility label **Dismiss**.

Links in a Quick Look preview open through the system on a best-effort basis. If the system refuses, nothing happens.

## Links

| Where | Plain click on an `http`, `https`, or `mailto` link | ⌘-click |
|---|---|---|
| Quick Look | Opens the link. | Opens the link. |
| Document window, **Reading** mode | Opens the link. | Opens the link. |
| Document window, **Edit** mode, **Rendered** surface, link inside an editable block | Opens the block editor. | Opens the link. |
| Document window, **Edit** mode, **Rendered** surface, link outside an editable block (for example in a callout paragraph or a footnote) | Opens the link. | Opens the link. |

Clicks on other links, wikilinks, and tags do nothing. In the settings **Live preview**, links do nothing.
