# Quick Look QA checklist

Manual checks, run on each supported macOS version, that the MD Preview Quick Look
extension renders Markdown correctly. This is the
release-gating GUI coverage described in [TESTING.md](../../TESTING.md) and
[Run the tests](../how-to/run-the-tests.md). The command-line self-test is described in
[Scripts](scripts.md#selftestsh).

CI cannot run these checks because hosted macOS runners have no display; see
[TESTING.md](../../TESTING.md).

Run the **full** checklist on every supported macOS before tagging a release:

| macOS | Codename |
|-------|----------|
| 13    | Ventura  |
| 14    | Sonoma   |
| 15    | Sequoia  |
| 26    | Tahoe    |

---

## Build under test

**Release sign-off needs a Developer ID–signed build.** Sign it with
`scripts/codesign.sh --config release` after `scripts/embed-provisioning-profiles.sh`
has embedded the Developer ID provisioning profiles for **both** the app and the
extension, and notarize it. See
[Run the signing pipeline on your Mac](../how-to/release-a-new-version.md#run-the-signing-pipeline-on-your-mac).
Only that build carries the extension's release entitlements
(`apple/PreviewExtension/PreviewExtension-release.entitlements`): the App Group
`group.com.openadviser.mdpreview`, which shares settings and the open-in-app handoff
slot with the app, and read-only file access, which loads images next to the note or
elsewhere in the vault. Its profiles authorize them.

The ad-hoc local build from
[Sign and install a local build](../how-to/sign-and-install-a-local-build.md)
(`scripts/dev-sign-install.sh Debug`) signs the extension with
`PreviewExtension-local.entitlements`, which has neither entitlement. In that build the
extension uses the default settings, cannot write the handoff slot, and loads no local
images. Results from it never count for sign-off. Ad-hoc builds that carry the full
entitlement set (`MDPREVIEW_FULL_APPEX_ENTITLEMENTS=1`, or `dev-sign-install.sh Release`)
have no provisioning profile, so App Group access does not behave as it does for users.
They do not count either.

Use the ad-hoc local build only to find problems early, and only for these checks:

| Ad-hoc local build | Checks |
|---|---|
| Can run | 1–5, 7–9, 12–15, 17, 19–32. Leave settings at their defaults; the extension does not read changes made in the app. |
| Cannot run | 6 (relative images and embeds), 10 (frontmatter settings), 11 (the image-heavy document), 16 (handoff), 18 (upgrade path) |
| Needs it | 16(e), which tests a build with no App Group. Run 16(e) on the ad-hoc local build and every other check on the Developer ID build. |

---

## How to run

1. **Install the build under test.** For sign-off, use the Developer ID–signed build
   described in [Build under test](#build-under-test). Install `MD Preview.app` to
   `/Applications` and **launch it once** so LaunchServices registers the embedded
   `PreviewExtension.appex`.
2. **Enable the extension** (first run only): in the app's **Enable MD Preview** sheet,
   click **Open Quick Look Settings** and turn on **MD Preview**. The location in System
   Settings varies by macOS version; see
   [Install and enable Quick Look](../how-to/install-and-enable-quick-look.md).
3. **Flush stale previews** after each rebuild:
   ```sh
   scripts/dev-reset-quicklook.sh
   ```
4. **Confirm registration and the bundle manifest** and capture the diagnostic block:
   ```sh
   scripts/selftest.sh
   ```
   Paste its `================ … ================` block into the per-version sign-off below.
   For the full bundle integrity check, open the app's **Status** tab and click
   **Run Self-Test**.
5. Work through **every** check in **both Light and Dark appearance**, and with
   **Wi-Fi OFF** for the offline checks (Mermaid, KaTeX). Test the actual Quick Look
   surfaces — Spacebar, the Finder preview pane, column view, and Spotlight — not just
   `qlmanage`.

Mark each cell `P` (pass), `F` (fail), or `n/a`. **Any `F` blocks the release** for that
macOS version. File failures with the pasted diagnostic block.

---

## Checks

Linked issues show the failure each check covers.

1. **Selection + ⌘C** — text is selectable and **⌘C copies** it, on **both** the
   **Rendered** and **Source** surfaces.
   ([QLMarkdown #177](https://github.com/sbarex/QLMarkdown/issues/177),
   [#109](https://github.com/sbarex/QLMarkdown/issues/109))
2. **Scrolling** — trackpad **and** scrollbar scroll the *content* (they do **not** drag
   the whole window); scrolling also works in full-screen.
   ([#102](https://github.com/sbarex/QLMarkdown/issues/102))
3. **Window size** — the preview opens at a **sensible size**; content is not tiny,
   zoomed wrong, or clipped.
   ([#190](https://github.com/sbarex/QLMarkdown/issues/190),
   [#134](https://github.com/sbarex/QLMarkdown/issues/134))
4. **Currency vs. math** — `it cost $5 and $10` renders as **plain currency text**, while
   `$x^2$` renders as **math** (the `$`-currency guard).
   ([#195](https://github.com/sbarex/QLMarkdown/issues/195))
5. **External links** — clicking a link **opens it in the default browser**; the link
   **never navigates inside the preview panel**.
6. **Relative images + embeds** — relative `![](img/…)` images **and** Obsidian
   `![[embed]]` images render. In an Obsidian vault, a note in a subfolder shows an
   image stored next to it (`![](img/a.png)`), one in a sibling folder
   (`![](../assets/a.png)`), and one written from the vault root; a `../` path that
   leaves the vault does not load. An oversized `data:` image shows the `[image too large]`
   placeholder. A missing or out-of-scope local image does not load, and the rest of the
   document still renders (no blank panel).
7. **Mermaid offline** — with **Wi-Fi OFF**, a `mermaid` diagram renders, with the
   **correct Light/Dark theme**, and makes **no network fetch**. Exercise flowchart,
   sequence, and class diagrams.
8. **KaTeX offline** — with **Wi-Fi OFF**, inline `$…$` and block `$$…$$` math renders;
   **fonts are present** (no tofu/boxes, no missing glyphs).
9. **Rendered / Source toggle and persistence** — the **Rendered** and **Source** toolbar
   buttons switch the surface, and the last surface chosen is used for the next preview.
10. **Frontmatter Properties panel** — a YAML frontmatter block renders as a
    **Properties table**; the **Show raw** and **Hidden** options of the
    **YAML frontmatter** setting work.
11. **Large-document graceful degradation** — a very large doc, an image-heavy doc, and a
    large-diagram doc each **never trip a kill / blank panel**; they degrade gracefully
    (truncation/placeholder/plain-text fallback) and always show **something**.
12. **All Quick Look surfaces** — the preview renders via **Spacebar**, the **Finder
    preview pane**, **column view**, and **Spotlight** preview. (Get Info's preview area
    is thumbnailer-driven and **out of scope**.)
13. **Diagnostic commands** — the commands in the appendix behave as documented:
    `qlmanage -p file.md` renders, `pluginkit -mAvvv` lists the extension, and
    `qlmanage -r` resets cleanly.

---

## Document window, editing, handoff, and export checks

Companion-app surfaces (see [Architecture](../explanation/architecture.md),
[Editing model](../explanation/editing-model.md), and [Export formats](export-formats.md)). Run these on the same
per-macOS matrix as checks 1–13; record results in the matrix below.

14. **Document window** — open a `.md` both via **File → Open** in the app and via
    Finder **right-click → Open With → MD Preview**. Exercise **all 4 mode combos**
    (reading/editing × rendered/source) via the window's segmented controls — each
    switch preserves content and never loses an in-progress edit. Type a burst in
    the raw editor, press **⌘Z mid-burst** (within ~1 s), keep typing, ⌘Z again —
    no crash, one undo step per burst. Modify the file externally (e.g. `echo x >>
    file.md` in Terminal) — the document picks up the change (or prompts) without
    corrupting the buffer. Flip **system dark mode** with the window open — the
    rendered surface re-themes; an open block edit is committed/cancelled first,
    never silently destroyed.
15. **Block edit (live preview)** — click a paragraph/heading/list/table/fence/quote
    in the rendered surface → an in-place editor appears seeded with that block's
    markdown. **Esc** cancels (block unchanged); **⌘↩** (or clicking away) commits
    and the whole document re-renders with the edit applied. Start an edit, then
    **File → Export mid-edit** — the export contains the settled text and the edited
    block is never lost. Commit an edit and immediately re-click the same block
    ("fast re-edit" during apply) — the second edit is not silently dropped.
16. **Handoff QL → app** — see
    [Menus and keyboard shortcuts](menus-and-keyboard-shortcuts.md#quick-look) for the
    **Open in MD Preview** behavior. (a) Space on `~/Documents/handoff-test.md`
    → click **Open in MD Preview** → the app opens that file. (b) Then `open
    "mdpreview://open"` in Terminal → app logs "no pending file" (slot consumed
    once, no replay). (c) If (a) didn't activate the app: the Open-With banner
    appears at the top of the preview, and right-click → Open With → MD Preview still
    opens the file. (d) On a QL surface that previews a **temp copy** (e.g.
    Spotlight): the banner shows immediately, no pending-open request is written,
    and the app is not opened.
    (e) On the ad-hoc local build, which has no App Group (see
    [Build under test](#build-under-test)): no crash, preview keeps working. (f) Preview file A,
    click, then preview file B in the same Finder window, click → the app opens B,
    no leftover banner. (g) Repeat the banner check in **light + dark**.
17. **Export** — from a doc with math + Mermaid + a sibling relative image:
    - **HTML**: open the exported file with **Wi-Fi OFF and a network monitor
      attached** — zero requests; math (with KaTeX fonts, no fallback glyphs) and the
      image render; Mermaid diagrams render as SVG, but HTML labels are removed
      and the warnings sheet lists "Mermaid HTML label removed from exported
      diagram (foreignObject)"; no toolbar chrome; the warnings sheet also lists
      any degraded (remote/oversized/SVG) images.
    - **PDF**: multi-page doc → real pagination (no split code blocks/tables,
      headings attached to their content). Export a **dark-mode** document → the PDF
      is **light**. Export while on the **source surface** → output is the rendered
      document, and the window returns to source afterwards.
    - **DOCX/ODT**: open in Word/Pages/LibreOffice — math appears as TeX source,
      Mermaid as its source block; the **fidelity-note sheet** appeared after the
      export. Type a keystroke in the raw editor first — the export contains it.
18. **LaunchServices upgrade path** (`n/a` for 1.0.0, which has no previous public
    release) — on a machine with the previous public release installed and the
    extension **enabled**: upgrade, relaunch the app once. MD Preview appears in
    Finder's **Open With** list for `.md` (Editor role registered), the **default**
    Markdown app is unchanged (Alternate rank), and the Quick Look extension is
    **still enabled** (enablement persisted across the upgrade).
19. **Accessibility spot-checks** — with **VoiceOver on**:
    - App document window: tab to the two segmented controls — VO announces
      "Reading or editing mode" and "Rendered or source view" plus the selected
      segment; open a file larger than 4 MiB (4,194,304 bytes) in Edit+Source and
      confirm VO reads the notice "This document is larger than 4 MB, so the source
      editor is read-only." above the editor.
    - Quick Look appex: trigger the open-in-app fallback banner (e.g. preview from a
      QL temp copy and click "Open in MD Preview") — VO focuses/reads the banner group:
      "To edit, open the file with MD Preview (right-click → Open With)".
    - Export warnings sheet: export a math/Mermaid document to DOCX — VO reads the
      sheet title ("Exported Word (.docx) with N notes") and each bulleted warning.
    - Block edit: in Edit+Rendered, click a block under a heading — VO announces
      "Edit Markdown block — {heading}, edit text"; Escape returns focus to the
      restored block (never drops to the window); ⌘↩ commits and focus lands on the
      updated block (the document root only if the block was removed); no announcement storm while typing/committing (aria-live is off
      during editing) but a reading-mode re-render is still announced.
33. **Focused-document menu routing** — the XCTest bundle has no host app, so
    it has no key window or responder chain and cannot exercise how the File
    menu picks its target; this check covers it. Open two documents, A and B,
    and make a different unsaved edit in each. Focus A and choose **File ›
    Save…**: only A is saved, and B keeps its edit and its edited state. Focus B
    and choose **File › Duplicate**: the untitled copy contains B's text, not
    A's. Edit A again, focus A, choose **File › Revert To Saved** and confirm:
    A returns to its saved text, and B is unchanged. Repeat Save and Duplicate
    with ⌘S and ⇧⌘S after switching windows from the **Window** menu.

### Document window, editing, handoff, and export results matrix

| #  | Check                                        | 13 Ventura | 14 Sonoma | 15 Sequoia | 26 Tahoe |
|----|----------------------------------------------|:----------:|:---------:|:----------:|:--------:|
| 14 | Document window (open/modes/undo/external/dark) |         |           |            |          |
| 15 | Block edit (cancel/commit/mid-edit export/re-edit) |      |           |            |          |
| 16 | Handoff QL → app (a–g)                       |            |           |            |          |
| 17 | Export HTML / PDF / DOCX / ODT               |            |           |            |          |
| 18 | LaunchServices upgrade path (n/a for 1.0.0)  |            |           |            |          |
| 19 | VoiceOver / aria-live spot-checks            |            |           |            |          |
| 33 | Focused-document Save / Duplicate / Revert   |            |           |            |          |

---

## Block editor checks

All in the app document window, **Edit + Rendered** unless noted. Background:
[Editing model](../explanation/editing-model.md).

20. **Dark-mode editor chrome.** In dark appearance, click a paragraph: the
    textarea is dark (no white flash), scrollbars are dark,
    task-list checkboxes render dark. Mouse entry shows NO focus ring; opening the
    same block via keyboard/host path shows a system-accent ring.
21. **Typographic identity.** Click an H1: it edits at heading size/weight (the
    `#` prefix appears; no collapse into a small mono field). A paragraph edits at
    body size; a code fence stays monospace. Entering or leaving edit does not move
    the content below the block.
22. **Caret at click line.** Click mid-sentence in a multi-line paragraph — the
    caret lands on the clicked line at (or near) the clicked word, never at
    position 0. Click a list item: only THAT item's source opens (not the whole
    list); its bullet/number stays visible while editing.
23. **No-flash commit (Mermaid doc).** Open a document with 2+ Mermaid diagrams +
    images; edit a paragraph and ⌘↩: the committed text appears with NO
    full-page flash, diagrams do NOT collapse to placeholder text, images do not
    re-decode/flicker, and scroll does not jump. The committed text never briefly
    shows the old text.
24. **Click-through.** While editing block A (dirty), click block B: A commits
    and B opens (one click) with the caret at the click point. Escape still cancels
    and discards the typed text.
25. **⌘S with an open edit.** Type in a block edit (do not blur), press ⌘S
    (**File › Save…**): the saved file on disk CONTAINS the in-progress text.
    Type in a block edit again, quit the document window's web content process
    (`com.apple.WebKit.WebContent`) in Activity Monitor, and press ⌘S: the save
    completes without hanging and writes the last applied text (the text typed
    in the quit process is lost with it).
26. **⌘Z routing.** Mid block-edit, ⌘Z undoes typing INSIDE the textarea (or the
    menu item is disabled) — the document buffer is never mutated under the open
    edit. After commit, ⌘Z reverts the block edit as one step.
27. **Shortcuts + menu.** ⇧⌘E toggles Reading/Edit, and ⌘1/⌘2 switch
    Rendered/Source. The File menu shows **Save…** (⌘S), **Duplicate** (⇧⌘S) and
    **Revert To Saved** after **Close**. ⇧⌘S opens an untitled copy; **Revert To
    Saved** asks for confirmation, then restores the last saved text. With no
    document window focused (only the settings window open), the View, Export and
    save commands beep and do nothing.
28. **Surface switch with an open edit.** Type in a block for over 10 seconds, switch to
    Edit+Source (⌘2): the native editor shows the buffer INCLUDING the edit
    (nothing lost). Repeat with an untouched multiline CRLF paragraph and
    verify that the document stays clean and its line endings are unchanged.
    In a saved file, type in a block and press ⌘W without leaving the block.
    Reopen the file and verify the edit. Repeat with ⌘Q and with a source
    edit made less than a second before closing. If prompted, choose Save.
29. **First paint.** Open a document in dark mode: no white flash before the
    first render (window background matches; webview revealed on first render).
30. **IME.** With a Japanese input source, compose text in a block edit and click
    elsewhere mid-composition: the composition completes/commits without mangling;
    Escape during composition cancels the composition, not the edit.
31. **Hover affordance.** In Edit+Rendered, prose blocks show an I-beam cursor +
    faint hover tint; links keep the pointer cursor; plain-click on a link opens
    the block edit, ⌘-click follows the link. Drag-selecting text does not open
    an editor on mouse-up.
32. **Focus after commit.** After ⌘↩, focus lands on the updated block (not the
    document root); a rejected or stale edit is announced through the status
    region ("Edit could not be applied. The block was restored.").

### Block editor results matrix

| #  | Check                                   | 13 Ventura | 14 Sonoma | 15 Sequoia | 26 Tahoe |
|----|-----------------------------------------|:----------:|:---------:|:----------:|:--------:|
| 20 | Dark editor chrome / focus ring         |            |           |            |          |
| 21 | Typographic identity / no layout jump   |            |           |            |          |
| 22 | Caret at click line / item granularity  |            |           |            |          |
| 23 | No-flash commit (Mermaid + images)      |            |           |            |          |
| 24 | Click-through B-while-editing-A         |            |           |            |          |
| 25 | ⌘S with open edit (and quit web process) |            |           |            |          |
| 26 | ⌘Z routing (mid-edit vs post-commit)    |            |           |            |          |
| 27 | ⇧⌘E / ⌘1 / ⌘2 / File save commands / no window |            |           |            |          |
| 28 | Surface switch settles the open edit    |            |           |            |          |
| 29 | First-paint flash (app)                 |            |           |            |          |
| 30 | IME composition safety                  |            |           |            |          |
| 31 | Hover/cursor/link/drag-select behavior  |            |           |            |          |
| 32 | VO focus-after-commit + status region   |            |           |            |          |

---

## Per-macOS results matrix

Fill the column for the macOS version under test. `#` refers to the numbered checks above.
Run each check in both Light and Dark appearance. If the results differ, record the worse
one and note it.

| #  | Check                                   | 13 Ventura | 14 Sonoma | 15 Sequoia | 26 Tahoe |
|----|-----------------------------------------|:----------:|:---------:|:----------:|:--------:|
| 1  | Selection + ⌘C (Rendered & Source)      |            |           |            |          |
| 2  | Scrolling (trackpad + scrollbar)        |            |           |            |          |
| 3  | Sensible window size                     |            |           |            |          |
| 4  | `$5/$10` currency vs `$x^2$` math        |            |           |            |          |
| 5  | Links open in default browser            |            |           |            |          |
| 6  | Relative images + `![[embeds]]`          |            |           |            |          |
| 7  | Mermaid offline (Light/Dark)             |            |           |            |          |
| 8  | KaTeX offline + fonts                    |            |           |            |          |
| 9  | Rendered/Source toggle + persistence     |            |           |            |          |
| 10 | Frontmatter Properties panel             |            |           |            |          |
| 11 | Large-doc graceful degradation           |            |           |            |          |
| 12 | Spacebar / preview pane / column / Spotlight |        |           |            |          |
| 13 | `qlmanage -p` / `pluginkit` / `qlmanage -r` |         |           |            |          |

---

## Per-version sign-off

Copy this block per macOS version tested and attach the `scripts/selftest.sh` diagnostic
output.

```
macOS version:   __________  (e.g. 14.6.1 / 23G93)
Architecture:    __________  (arm64 / x86_64)
MD Preview build: _________  (MARKETING_VERSION + commit)
Signing:         Developer ID + both provisioning profiles [ ]  (16(e): ad-hoc local build)
web bundle:      __________  (manifest version [hash] from selftest.sh)
Appearance:      Light [ ]   Dark [ ]
Wi-Fi OFF for offline checks (7, 8):  [ ]
Tester:          __________
Date:            __________
Overall:         PASS [ ]   FAIL [ ]
Notes / failures (with check #):
  -
```

---

## Appendix — diagnostic commands

```sh
# Is the extension registered & enabled? (header flag: + enabled, - disabled)
pluginkit -mAvvv -p com.apple.quicklook.preview | grep -A1 com.openadviser.mdpreview.PreviewExtension

# Registration probe (what CI runs). An unregistered extension is reported as INFO.
# Exits non-zero only if pluginkit enumeration fails, or if MDPREVIEW_APP names a
# bundle whose app, extension, manifest, or extension entitlements are missing:
scripts/selftest.sh --ci

# Full local diagnostic: registration + enablement + competing Markdown extensions +
# bundle manifest version/hash + a real `qlmanage -p` render of a sample .md:
scripts/selftest.sh

# Render a specific file through Quick Look (opens a preview window):
qlmanage -p /path/to/file.md

# Reset Quick Look after a rebuild (reload generators, purge cache, restart quicklookd):
scripts/dev-reset-quicklook.sh
#   …equivalently:
qlmanage -r
qlmanage -r cache
killall -KILL quicklookd

# Manually (re)register a locally built appex without installing to /Applications:
pluginkit -a "/Applications/MD Preview.app/Contents/PlugIns/PreviewExtension.appex"
```
