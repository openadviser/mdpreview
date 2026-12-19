# Changelog

All notable user-facing changes will be documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.0] - 2026-12-19

### Added

- Native Markdown Quick Look preview with offline CommonMark, GFM, Obsidian-style
  callouts, highlights, wiki links and embeds, KaTeX math, Mermaid diagrams, and
  syntax highlighting. All rendering assets are bundled; no CDN is contacted.
- Companion app with rendered/source surfaces, in-place block editing, raw-source
  editing, themes, custom CSS, onboarding, and a built-in Self-Test.
- File menu **Save…** (⌘S), **Duplicate** (⇧⌘S), and **Revert To Saved** for
  documents, alongside autosave. **Save…** and **Duplicate** first finish a
  block edit that is still open. If that edit cannot be applied, is not
  confirmed by the editor, or does not arrive within 1.5 seconds, they fail
  with an explanation and write nothing, rather than save or copy the text
  without it. Pressing ⌘S while a save is still waiting fails with **a save is
  already in progress** and writes nothing.
- Markdown feature toggles and flavor presets. Turning GitHub Flavored Markdown
  off, which the **CommonMark Strict** preset does, switches off only the GFM
  syntax: tables, strikethrough, bare-URL links, task lists, footnotes, and
  definition lists are shown as text. Obsidian syntax, math, Mermaid diagrams,
  and YAML frontmatter display have their own settings and are not affected.
  The **CommonMark Strict** preset also turns Obsidian syntax off, but leaves
  math and Mermaid as they were.
- Local images resolve from the note's own folder, including `../` paths that
  stay inside the document's folder or Obsidian vault. Inside a vault, a path not
  found next to the note is also tried from the vault root.
- HTML, PDF, DOCX, and ODT exports. HTML exports are self-contained and keep
  KaTeX fonts for offline viewing.
- Quick Look-to-app handoff and shared settings through an App Group.
- Public contribution, security, support, governance, privacy, and release
  documentation.
- Reproducible bundled third-party license inventory.

### Changed

- Save, Close and Quit now finish open block edits before asking macOS to
  save the document. Switching to Source also checks for an edit after a
  long typing session.
- Opening and leaving a block unchanged preserves mixed line endings. Files
  containing lone carriage returns use Source for editing so a rendered block
  cannot overwrite the wrong lines. The source editor also preserves changes
  to the Unicode normalization of UTF-8 text.
- Saving a document that was not UTF-8 keeps its original text encoding. A
  document can be saved when its encoding is known: a byte-order mark, an
  encoding and byte order recorded with the file, UTF-8, or the Windows-1252
  or ISO Latin-1 fallback for a file without NUL bytes. These files open but
  are never saved, so edits are never written in a guessed encoding: UTF-16
  and UTF-32 files without a byte-order mark or a recorded encoding, files
  with NUL bytes in an encoding MD Preview cannot identify, files without NUL
  bytes or line breaks that could be either UTF-16 or UTF-32 or a Western
  encoding, and files whose byte-order mark disagrees with the recorded
  encoding.
- A document that can never be saved opens with editing turned off. Choosing
  **Edit** keeps the window in **Reading** and shows a notice that explains
  why and suggests converting the file to UTF-8.
- Every save is checked by reading the new bytes back the way the app opens
  files. A save fails, and the file on disk is not changed, if the file would
  reopen as different text, in a different encoding, or as a document that
  cannot be saved. This also catches a character written as a different one,
  such as `〜` in Shift JIS.
- Files opened in the app use the encoding recorded in their
  `com.apple.TextEncoding` attribute by TextEdit and other Mac apps, when it
  matches the file's bytes, including a UTF-16 or UTF-32 byte order on bytes
  that are also valid UTF-8. When a byte-order mark disagrees with that
  attribute, the file is shown as the byte-order mark says, unless that
  reading contains NUL characters. Saving records
  the encoding used, so the file reopens in the same encoding. A file tagged as
  ASCII opens as UTF-8.
- UTF-32 text without a byte-order mark is recognised even when it contains no
  spaces or line breaks.

### Security

- Hardened web-view navigation, CSP, asset scoping, input caps, and export validation.
- HTML export reads local images under the same rules as the live preview. It
  does not inline symbolic links, named pipes, or other files that are not
  regular files, and it does not fall back to a vault-root file when the file
  next to the note exists but cannot be read. It uses the folder or vault that
  the window's preview fixed when the window opened, so a `.obsidian` folder
  created later does not let the export embed images from outside that folder
  or vault.
- The release disk image is signed with the Developer ID certificate before it
  is notarized, so Gatekeeper accepts the disk image itself.
- Updated the offline renderer to Mermaid 12.4.1, markdown-it 15, js-yaml 5,
  and highlight.js 11.13. Updated Mermaid's copy of KaTeX to a patched
  version. Markdown math rendering uses KaTeX 0.19.1.

[Unreleased]: https://github.com/openadviser/mdpreview/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/openadviser/mdpreview/releases/tag/v1.0.0
