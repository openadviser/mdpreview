# Testing MD Preview

Four levels, from instant (no setup) to full Quick Look in Finder. Levels 1–2 need **nothing but Node** and are the fastest way to see it work.

Step-by-step guides: [Run the tests](docs/how-to/run-the-tests.md), [Build MD Preview from source](docs/how-to/build-from-source.md), and [Sign and install a local build](docs/how-to/sign-and-install-a-local-build.md). Every script and its flags are listed in the [scripts reference](docs/reference/scripts.md).

## 1. Renderer unit tests — instant, zero setup

The portable renderer (markdown-it pipeline, GFM + Obsidian, KaTeX, Mermaid detection, frontmatter, asset rewrite, bridge validation, adversarial/ReDoS cases) is plain JS. The suite also covers source-map emission (`data-source-*`), the edit-block state machine, the capability-gated toolbar, and the export helpers (HTML assembly/chrome-strip/inlining, `print.css`, and the `renderRichTextHTML` DOCX/ODT profile goldens):

```sh
cd shared
npm ci          # first time only
npm test        # renderer test suite
npm run typecheck
```

## 2. Browser harness — see it render in ~10 seconds (no Xcode, no signing)

```sh
cd shared
npm run dev     # builds the bundle, serves it, prints a URL
```

Open **http://localhost:4173/__dev_harness.html**. This runs the **exact viewer the Quick Look extension runs** (only the native host is stubbed). You get a sample doc exercising a GFM table + task list, an Obsidian callout / `==highlight==` / `#tag` / `[[wikilink]]`, KaTeX math (incl. the `$5`/`$10` currency guard), a fenced+highlighted code block, a `$$…$$` block, and a **Mermaid** diagram — with live **Preview/Source**, **theme** (github/typeset), and **light/dark** toggles in the dev bar.

> Edit `shared/dev/harness.html` (the `<script type="text/markdown">` block) to try your own Markdown.
>
> Limitation: relative images (`![](./x.png)`) and Obsidian `![[embeds]]` show as placeholders here — they resolve through the *native* extension's `mdpreview-asset:` handler (broad-read entitlement), which the browser can't provide. Inline `data:`/`https:` images render fine. Everything else is the real output.

## 3. macOS Swift tests + build

```sh
cd apple
xcodegen generate
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview -configuration Debug \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build   # app + appex
xcodebuild -project mdpreview.xcodeproj -scheme mdpreview -configuration Debug \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test    # Swift test suite
```

The Swift suites (`apple/Tests/`) cover, beyond the bridge/contract, settings, and asset-resolver tests:

- **Document layer** — `MarkdownDocumentTests` (open/save/autosave/undo/external-change), `MarkdownTextBufferTests` (line index, `[start,end)` splice, LF/CRLF/no-final-newline, bounds rejection), `DocumentViewPolicyTests` (which content host each ViewState combo gets), `DocumentMenuCommandTests` (File menu Save / Duplicate / Revert To Saved: selectors, validation, beep with no document window), `SaveSettlePolicyTests` (an explicit save or Duplicate settles an open block edit first, waits for the edit's own verdict even while it is being applied, and fails without writing when the edit times out, is rejected, or fails, or when the settle call fails; per-save tokens so a late reply to a timed-out save cannot complete the next one; an overlapping save fails at once), `SettleEditsOutcomeTests` (settle result decoding, and which WebKit call failures count as no live editor), `DocumentEncodingTests` (BOM-less UTF-16/UTF-32 round trips, UTF-16 byte order chosen from the text, undetermined byte order that refuses saves, the `com.apple.TextEncoding` attribute honoured on open and revert and written back on save and autosave, NUL-bearing files that refuse saves, file-backed saves of unrepresentable text).
- **Export services** — `ExportCoordinatorTests` (save panel → pipeline → warnings sheet, single-flight, export takes the window's frozen asset scope), `AssetDataURIBuilderTests` (image inlining caps, note-relative and vault-root resolution, `..` confinement, refusal of symbolic links, named pipes, and unreadable note-relative files, a vault marker created after the scope froze not widening HTML export), `RichTextExportTests` + the pre-import validator (egress/caps), `PDFExportSmokeTests` (real `printOperation` → `%PDF`; skip-gated on headless runners).
- **Handoff** — `QuickLookHandoffTests` / `PendingOpenHandoffTests` (App Group pending slot write/consume-once, Quick Look temp-copy guard, classifier parity).
- **Factory/contract v2** — `RenderRequestFactoryTests` (lowercase renderToken regression), `ContractTests` (schema round-trip incl. ViewState/capabilities).

The test bundle has no host app, so a document under test has no window. When such a document presents an error, AppKit has nowhere to attach a sheet and runs an app-modal alert, which blocks the run until CI kills the job. (A sheet on an `NSWindow` the test creates itself returns at once and is harmless.) Two rules follow:

- Create every document with `makeTestDocument()` or wrap it in `cleanUpAtTeardown(_:)` (`apple/Tests/TestDocuments.swift`). A document left dirty autosaves seconds later, during another test. If that autosave fails, AppKit has no window for a sheet and calls `NSAlert.runModal`.
- Save through `save(to:ofType:for:completionHandler:)`, never `saveDocument(_:)` or other paths that present errors.

The [macOS CI jobs](docs/how-to/run-the-tests.md#know-what-ci-runs) run on
pull requests, pushes to `main`, and manual dispatch. They set a 60-second per-test
allowance (`-test-timeouts-enabled YES`), so a hang fails the test that is
running and names it in the log. That test may differ from the one that left
a document dirty.

## 4. Real Quick Look in Finder

This needs a **signed, registered, enabled** extension — the inherent macOS gate.

1. `cd shared && npm run build` then `cd ../apple && xcodegen generate && open mdpreview.xcodeproj`.
2. In Xcode → the **mdpreview** target → **Signing & Capabilities**, set your **Team**, then **Run** (⌘R). Xcode registers the embedded extension automatically.
   - **Free / personal Apple ID:** the **App Group** and the **broad-read** entitlement require a *paid* Apple Developer Program account. For an ad-hoc smoke test, use `scripts/dev-sign-install.sh Debug`; it signs the Quick Look extension with `PreviewExtension-local.entitlements`, so core rendering works without those capabilities (you lose relative-image/embed rendering and app↔extension settings sync; defaults + `data:`/`.textbundle` images are fine). To force the full debug entitlement set, run `MDPREVIEW_FULL_APPEX_ENTITLEMENTS=1 scripts/dev-sign-install.sh Debug`.
   - **Full features + a shippable build:** paid account → see [`docs/how-to/release-a-new-version.md`](docs/how-to/release-a-new-version.md) (Developer-ID signing + notarization via `scripts/`).
3. Enable it: **System Settings → General → Login Items & Extensions → Quick Look** (macOS 15+) or **System Settings → Privacy & Security → Extensions → Quick Look** (macOS 13–14) → turn on **MD Preview**.
4. Sanity-check: `scripts/selftest.sh` (registration + UTI + bundle integrity + a sample render). If a preview looks stale: `scripts/dev-reset-quicklook.sh`.
5. Press **Space** on a `.md` file in Finder.

## 5. Full QA matrix (per macOS version)

Walk [`docs/reference/quick-look-qa-checklist.md`](docs/reference/quick-look-qa-checklist.md) on each supported release (macOS 13–Tahoe): selection/Cmd-C, scroll, window size, `$`-currency, links open in the browser, relative images + `![[embeds]]`, offline Mermaid + math, source/preview persistence, frontmatter panel, large-doc graceful degradation, and the Spotlight / preview-pane / column-view surfaces. The checklist's **document window, editing, handoff, and export section** (checks 14–19 and 33) adds the document window, block editing, the Quick Look → app handoff, exports, the LaunchServices upgrade path, VoiceOver spot-checks, and focused-document routing of Save, Duplicate and Revert To Saved; the **editor polish section** (checks 20–32) covers the rendered editor's interaction details. The export-specific manual steps below are the condensed per-release version of checklist check 17.

### Export manual QA

The export pipelines are covered headless (vitest assembly goldens; XCTest image-inlining, JSC profile render, pre-import validator, docx/odt zip-magic smoke, and a real `printOperation` → `%PDF` smoke). The PDF/docx smokes are skip-gated on runners without WebKit/AppKit importer plumbing — on such CI hosts, verify manually per release:

- **HTML**: File > Export > HTML on a doc with math + Mermaid + a sibling image; open the file offline (network monitor attached) — zero requests, math (with KaTeX fonts)/diagram/image render, no toolbar, warnings sheet lists any degraded (remote/oversized/SVG) images.
- **PDF**: export a multi-page doc; verify real pagination (no split code blocks/tables, headings attached, light background, no chrome). A "fallback snapshot" warning means `printOperation` failed — investigate before shipping.
- **DOCX/ODT**: export and open in Word/Pages/LibreOffice; math appears as TeX source, Mermaid as its source block, and the fidelity-note sheet appeared after export. Type a keystroke in the raw editor first — the export must contain it (buffer flush).
- **Typing burst mid-export**: Cmd-Z after an export leaves the document unchanged (export never touches the buffer).
