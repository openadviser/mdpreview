# Editing model

MD Preview lets you edit a Markdown file in two ways: by clicking a block in the
rendered document, or by editing the raw source. This page explains how those
two editors share one file, how changes flow through the app, and why saving,
undo and text encodings behave the way they do. For the keys and menu items,
see [Menus and keyboard shortcuts](../reference/menus-and-keyboard-shortcuts.md).
For a guided first edit, follow
[Edit and export your first document](../tutorials/edit-and-export-your-first-document.md).

## Quick Look reads, the app edits

Quick Look is read-only by design. The extension is sandboxed with read-only
file access, and Quick Look sometimes previews a temporary copy rather than the
file itself. The renderer is told that editing is not allowed, so Quick Look
shows no editing affordances at all.

Editing happens in the companion app. **Open in MD Preview** in the Quick Look
toolbar hands the file over: the extension records the file's path in the
shared App Group and opens the app. The app accepts the path once, only within
60 seconds, and refuses paths that point into a Quick Look temporary container,
because editing a copy that the system is about to delete would lose your work.
If the handoff cannot complete, Quick Look tells you to open the file with
**Open With** instead.

## Two independent choices: mode and surface

A document window has two segmented controls, and they are independent:

- **Reading** or **Edit**: what you are doing.
- **Rendered** or **Source**: what you are looking at.

That gives four combinations:

| | Rendered | Source |
|---|---|---|
| **Reading** | Web view, read-only | Web view, highlighted source, read-only |
| **Edit** | Web view, click a block to edit it | Native text view, the whole file |

Keeping the two choices separate means you can read the source without risking
an accidental edit, and you can switch between the two editors without leaving
Edit mode.

## One buffer, one undo stack

Each open file is an `NSDocument` that owns one canonical text buffer. Both
editors write into that buffer, and nothing else does. The buffer has a
revision number that increases on every change: load, revert, edit, undo and
redo. That revision is what keeps the two editors, and the web view, from
acting on stale text.

Both editors also share the document's single undo manager, so ⌘Z walks back
through block edits and raw typing in the order you made them.

## Block editing in the rendered view

### Why blocks

Editing rendered HTML directly would mean converting HTML back to Markdown,
which loses information. Instead, every editable block carries the line range of
the Markdown it came from (see
[Rendering pipeline](rendering-pipeline.md#the-source-map)). Clicking a block
replaces it with a text area containing exactly those source lines. You edit
Markdown, and the app replaces those lines in the file. The rest of the file is
never rewritten.

Paragraphs, headings, blockquotes, lists and individual list items, tables,
horizontal rules and fenced code (including Mermaid fences) can be edited this
way. Callouts, display math, definition lists, footnotes and the Properties
panel do not carry line ranges, so clicking them does nothing. They can only be
changed in the source editor (**Edit** + **Source**).

Block editing is available for documents up to 256,000 bytes. Above that, use
the source editor. A click on a block then opens nothing; the viewer only
announces the reason through its status region, which VoiceOver reads but which
is not shown on screen.

### The edit cycle

1. **Open.** You click a block. The text area is filled from the viewer's copy
   of the Markdown text, never from the rendered HTML. Only one block can be
   open at a time.
2. **Commit or cancel.** ⌘↩ or moving focus away commits. Escape cancels. If
   the text did not change, a commit is treated as a cancel, so an untouched
   block never marks the document as edited.
3. **Post.** The viewer sends the new text to the app with four keys: a unique
   edit ID, the per-session render token, the document revision it was based on,
   and the line range.
4. **Validate.** Before changing anything, the app checks each key: the token
   must match this window, the edit ID must be well formed and not already
   applied, the revision must equal the current one, and the line range must fit
   the buffer. An edit that fails any check is dropped and the current document
   is rendered again, so the screen never shows text that is not in the file.
5. **Apply.** The app replaces the lines in the buffer and records one undo step
   named **Edit Block**.
6. **Re-render.** The app sends the new text back to the web view, which
   re-renders and patches only the blocks that changed.

While a commit is between steps 3 and 6, the edited block stays on screen as a
read-only placeholder and the viewer refuses to open another block. Without
that gate, a second edit could be based on a revision that is about to change,
and the app would have to drop it.

The revision check is strict on purpose. If you type in the source editor and
then commit a block edit that was opened earlier, the line numbers in that edit
may no longer point at the same text. Rejecting it is safer than guessing.

## Raw source editing

The **Edit** + **Source** combination uses a native `NSTextView`, not a web text
area. A native view gives you the standard macOS text system: find, undo, input
methods and accessibility. Smart quotes, dash substitution, text replacement,
autocorrect and spell checking are turned off because they would change
Markdown syntax as you type.

To stay responsive on large files, typing does not touch the buffer on every
keystroke. The editor's text is copied into the buffer at natural boundaries:

- after a 1-second pause in typing;
- when the editor loses focus;
- when you switch surface;
- at undo and redo;
- when a block edit arrives;
- before every render and every save.

The pause, focus, surface-switch, undo and redo, block-edit and save boundaries
also close the current typing undo group, so one ⌘Z undoes one burst of typing,
not one character. A render only copies the pending text into the buffer. The
web view is only updated when a web surface is about to become visible.

Files larger than 4 MiB open in the source editor as read-only, with a notice.
Whole-file text views and whole-buffer undo snapshots become slow at that size,
and reading stays available.

## Saving

Documents autosave in place, as standard macOS documents do. The File menu
also has **Save…** (⌘S), **Duplicate** (⇧⌘S) and **Revert To Saved**, which
are the standard `NSDocument` actions. Because documents autosave in place,
⇧⌘S is **Duplicate**, not **Save As…**, following the macOS convention.

A save you request yourself, as opposed to an autosave, has one extra step. If
a block edit is open or still on its way to the app, the save first asks the
web view to finish it, and waits up to 1.5 seconds for the result. If that
time runs out, the save fails with "The document couldn't be saved because a
block edit was still being applied." and the document stays edited, so you can
save again.

The edit can also arrive and be turned down. The app rejects a block edit that
no longer matches the document, for example because the block's text changed
in the meantime, and the edit is lost if the app cannot apply it. Either way
the buffer does not contain it, so the save fails with "The document couldn't
be saved because your last block edit couldn't be applied." The block shows the
document's current text again, the document stays edited, and the file on disk
is not changed. Make the edit again, then save.

The save waits for that edit's own result even when the web view reports the
edit as already being applied. The web view uses that state for any document
change that reaches it during a commit, including an undo, so the state alone
does not prove the app has the edit.

If the request to the web view fails, the app cannot tell whether an open edit
reached the buffer. The save fails with "The document couldn't be saved because
the editor didn't confirm your last block edit." and writes nothing.

A requested save never writes the file without your latest edit. The one
exception is a web view whose process has quit: the open edit went with it, so
the save writes the buffer as it is.

Only one requested save waits at a time. Pressing ⌘S again while a save is
waiting fails at once with "The document couldn't be saved because a save is
already in progress." and writes nothing. Each save carries its own token, so
a late answer meant for an earlier save that already timed out cannot complete
the current one.

Autosaves skip that wait. They write the buffer as it is, because an autosave
must never be blocked or failed by the web view.

When you close a document, the app first flushes any pending source typing
and asks the web editor to finish the current block. Otherwise macOS could
see a clean document and skip saving it. If the editor fails to confirm the
edit, the window stays open. Quitting runs the same check for open documents.

**Duplicate** waits the same way. AppKit writes the copy through a different
path from a requested save, so the app finishes the open block edit before it
makes the copy. The 1.5 seconds start when you choose **Duplicate**, so they
also cover a web view that is slow to answer. If the edit does not arrive in
time, the app shows "The document couldn't be duplicated because a block edit
was still being applied." and makes no copy. If the edit was rejected or could
not be applied, it shows "The document couldn't be duplicated because your last
block edit couldn't be applied." and makes no copy. If the request to the web
view fails, it shows "The document couldn't be duplicated because the editor
didn't confirm your last block edit." and makes no copy. Each **Duplicate**
makes at most one copy: an answer that arrives after the deadline is ignored,
and choosing **Duplicate** again while one is still waiting only beeps.

## Line endings

The app detects the dominant line ending (LF or CRLF) when it loads a file.
The block editor displays CRLF as LF, just as a web text area does. Closing
an unchanged block leaves its original line endings intact. If a file
contains a lone CR, use **Edit** + **Source**. The renderer counts that CR
as a line break and the document buffer treats it as text, so a rendered
block could otherwise replace the wrong lines.

Text you commit from a block edit is converted to that ending. The source
editor stores its text exactly as it appears in the editor, so a new line typed
there uses LF, even in a CRLF file. Lines outside a replaced block keep
their original endings. A file
without a final newline keeps that property when you block-edit its last line.

## Text encodings

Most Markdown files are UTF-8, but not all. A lenient decoder would replace
invalid bytes with U+FFFD, and the first autosave would then write that damage
back to disk. To avoid that, the app picks an encoding that reproduces the
file's bytes exactly, in this order:

1. a Unicode encoding identified by a byte-order mark: UTF-32, UTF-8 or UTF-16,
   in either byte order;
2. the encoding the file declares in its `com.apple.TextEncoding` extended
   attribute, which TextEdit and other Cocoa apps write;
3. if the file contains NUL bytes, UTF-32 or UTF-16 without a byte-order mark,
   in either byte order;
4. UTF-8 without a byte-order mark (this covers ASCII);
5. Windows-1252;
6. ISO Latin-1, which accepts any bytes and is the last resort.

Each candidate is checked by encoding the decoded text again and comparing the
bytes. Saves use the same encoding, with the byte-order mark if the original had
one, so a file you open and save without changes is written back byte for byte.
New documents are UTF-8 without a byte-order mark.

Opening a file and saving it are held to different standards. A file opens
whenever some encoding reproduces its bytes, so you can always read it. It can
be saved only when the encoding is known rather than guessed: a byte-order
mark that the extended attribute does not contradict, a declaration in the
extended attribute that names one exact encoding and byte order, UTF-8 without
NUL bytes, or the Windows-1252 or ISO Latin-1 fallback for a file without NUL
bytes that cannot also be read as UTF-16 or UTF-32. Every other document is
shown, and every save of it, including autosave, fails with "The document
couldn't be saved because its text encoding couldn't be determined." The file
on disk is not changed. Converting the file to UTF-8 in another app removes the
restriction.

Because no save of such a document can succeed, the app does not let you
start editing it. Choosing **Edit** leaves the window in **Reading**, and a
notice above the document explains why and suggests converting the file to
UTF-8. The block editor and the source editor both stay read-only, so you
never build up changes that cannot be kept. If **File › Revert To Saved**
reloads a file that has become unsaveable while you are editing, the window
returns to **Reading** with the same notice. The save refusal stays in place as
a backstop.

Every save is also checked against the open rules. The app reads the bytes it
is about to write, with the attribute it will write next to them, through the
same steps it uses to open a file. If they would open as different text, in a
different encoding, with a byte-order mark added or lost, or as a document
that cannot be saved, the save fails with the
encoding error described below and the file on disk is not changed. Without
this check a save could succeed and then reopen differently. For example,
`ï»¿A` saved as Windows-1252 is the bytes EF BB BF 41, which the next open
reads as a UTF-8 byte-order mark followed by `A`.

A byte-order mark and the extended attribute can disagree. When the attribute
names a different encoding that also reproduces the bytes exactly, the app
cannot tell which one is stale: the mark may be real, or the text may only
start with bytes that look like one. If the reading from the byte-order mark
contains U+0000 and the declared reading does not, the declared encoding is
used, because real text does not contain U+0000. Otherwise the file is shown as
the byte-order mark says, and it cannot be saved. For example, EF BB BF 41
declared as UTF-16 LE is shown as UTF-8 `A`, not as UTF-16 LE `믯䆿`, and is
never rewritten in either encoding.

Step 2 uses what another app already knew about the file, but only as a
candidate: a declaration that does not reproduce the bytes is ignored. A
declared ASCII is read as UTF-8, because ASCII is part of UTF-8 and keeping
ASCII would make every later non-ASCII edit unsaveable. A declared `utf-16` or
`utf-32` without a byte order is ignored, because it does not say which byte
order the file uses. A declared UTF-16 or UTF-32 byte order is used even when
the bytes are also valid UTF-8. MD Preview writes this declaration itself, and
an edit can leave a UTF-16 file whose bytes happen to be valid UTF-8: for
example `扁` (U+6241) saved as UTF-16 LE is the bytes 41 62, which also read as
UTF-8 `Ab`. Ignoring the declaration there would reopen the file as UTF-8 and
write the next edit in the wrong encoding. A save
replaces the file on disk, which drops the attribute, so after each save the
app writes the attribute again with the encoding it used. It does this for
every file that is not UTF-8 and every file that had the attribute; a plain
UTF-8 file stays without one.

Step 3 exists because a NUL byte is valid UTF-8. Without it, a UTF-16 file
with no byte-order mark would open as UTF-8 with a NUL after every Latin
letter. A wide reading is a candidate only when the data divides into whole
code units, the round trip is exact, and the decoded text contains no U+0000.
When several readings pass, the text's own evidence picks one, as described
below. When only one passes and it is UTF-32, it is used, because it is the
only reading of the file as text; `😀😀!` has no whitespace and only one
character in the Basic Multilingual Plane, but still displays correctly. When
only one UTF-16 reading passes, it is used only if its text contains whitespace
or its NUL bytes sit where UTF-16 puts them; otherwise the file is more likely
binary data with stray NULs. Step 3 is a guess, so a file opened through it is
shown but never saved.

For UTF-16 the byte order is the hard part. Text read in the wrong byte order
is often still valid UTF-16 that round-trips: `一` (U+4E00) read the other way
is `N` (U+004E). So neither the round trip nor the position of the NUL bytes
settles it, and counting ASCII letters points the wrong way. The app counts
whitespace instead, across all the UTF-32 and UTF-16 readings that pass. Tabs,
line breaks and spaces read in the wrong order become rare characters such as
U+0A00 and U+2000, and almost every text file has some. If the whitespace
counts are equal, the reading with fewer unassigned, private-use or control
characters wins, and if that is also equal the first of UTF-32 LE, UTF-32 BE,
UTF-16 LE and UTF-16 BE is shown. This choice only decides what you see. Even a
good guess can be wrong, for example when the text itself contains U+2000 EN
QUAD, which reads as a space in the other byte order. Writing edits on a guess
could store them in the wrong byte order, which is why the file cannot be
saved.

A file that contains NUL bytes but matches none of the wide encodings still
opens, through steps 4 to 6, but MD Preview cannot tell what its real encoding
is, so it cannot be saved either.

A UTF-16 file without a byte-order mark and without any NUL bytes, for example
one written entirely in a non-Latin script, is recognised only when its
extended attribute declares it. Otherwise it opens through steps 4 to 6 like
any other file without NULs. Its bytes may also be valid Windows-1252: UTF-16
BE `日本語` is 65 E5 67 2C 8A 9E, which is also Windows-1252 `eåg,Šž`. Saving
an edit in Windows-1252 would leave a file that is no longer valid UTF-16. So
a file that reaches steps 5 and 6 without NUL bytes is not saveable when it
also reads exactly as UTF-16 or UTF-32 and has no line-feed or carriage-return
byte. The line-break test separates the two cases: in UTF-16 and UTF-32 a line
break always includes a NUL byte, so wide text without NULs has none, while
almost every legacy text file has one. The trade-off is that a one-line legacy
file of even length, such as Windows-1252 `résumé`, also opens read-only for
saving. A UTF-16 file without NULs whose characters happen to contain a 0A or
0D byte, such as `上` (U+4E0A), is still read through steps 4 to 6 (`上` alone
opens as UTF-8 `N` followed by a line feed) and stays saveable in that encoding.
The same ambiguity reaches the UTF-8 steps: UTF-16 BE `明月` (66 0E 67 08) is
also valid UTF-8 holding control characters, and an accidental UTF-8 byte order
mark can start BOM-less UTF-16 (EF BB BF 00 61 00 is UTF-16 LE `\u{BBEF}\u{BF}a`).
A UTF-8 (including a UTF-8 byte order mark), Windows-1252 or ISO Latin-1
reading that holds a control character Markdown does not use (C0, DEL or C1), of
bytes that also read exactly as UTF-16 or UTF-32, is shown but not saveable
unless a declared encoding gives a usable reading. Byte-order marks are not
proof on their own either: `FF FE 00 00` starts both UTF-32 LE and UTF-16 LE.
So any reading holding such a control character, with or without a byte-order
mark, is saveable only when no other Unicode encoding reads the bytes exactly,
or when a declaration of its own encoding fits. Files of ordinary text are
never affected; a file of pasted terminal output with escape codes may open
read-only for saving. Ordinary text never contains those characters, so it is
unaffected.

If you add a character the original encoding cannot represent, for example an
emoji in a Windows-1252 file, the save fails with an error that names the
encoding, and the file on disk is not changed. The open-rules check above also
catches converters that silently replace a character with a similar one:
`〜` (U+301C WAVE DASH) saved as Shift JIS reads back as `～` (U+FF5E
FULLWIDTH TILDE). Such a save fails with the same error. MD Preview never
writes a lossy conversion.

Quick Look does not do this. It is read-only and may read only a prefix of a
large file, so it decodes as UTF-8 leniently.

## Changes made by other apps

The app relies on the standard `NSDocument` handling of files that change on
disk while they are open. It does not add a conflict dialog of its own. When a
document is reverted to the version on disk, the undo history is cleared
(because those steps no longer apply), any pending text from the source editor
is discarded, and both surfaces are refreshed from the new buffer.

## Untitled documents and images

Local images are resolved relative to the document's folder. Inside an
Obsidian vault, a path that does not exist there is also tried from the vault
root (see
[Security and privacy model](security-and-privacy-model.md#layer-3-local-files-go-through-one-gate)).
A new, untitled document, such as one made with **Duplicate**, has no folder
yet, so its images do not load. They appear after you save the document and
open it again.

## Related pages

- [Architecture](architecture.md)
- [Rendering pipeline](rendering-pipeline.md)
- [Design decisions](design-decisions.md)
- [Menus and keyboard shortcuts](../reference/menus-and-keyboard-shortcuts.md)
- [Renderer bridge contract](../reference/renderer-bridge-contract.md)
