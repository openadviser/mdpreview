# Limits and security controls

This page lists every size limit, timeout, network rule, file-access rule, and entitlement that MD Preview applies. For the reasoning behind them, see [Security and privacy model](../explanation/security-and-privacy-model.md). To report a vulnerability, follow [SECURITY.md](../../SECURITY.md). For data collection, see [PRIVACY.md](../../PRIVACY.md).

MiB means 1,048,576 bytes.

## Document size limits

| Limit | Value | Behavior when exceeded |
|---|---|---|
| Quick Look read | 8 MiB | Only the first 8 MiB is read. The preview starts with a block quote: **Note:** this document is large and was truncated for preview. |
| App rendering | No limit | The whole document is rendered. |
| Source surface highlighting | 256,000 bytes of UTF-8 | The first 256,000 bytes are shown as plain text with the notice **This document is too large to display with syntax highlighting; showing truncated plain text.** |
| Block editing on the **Rendered** surface | 256,000 bytes of UTF-8 | Clicking a block does not open the block editor. No message is shown on screen; VoiceOver announces **This document is too large to edit blocks in place. Switch to Source to work with the text.** |
| Source editor editable | 4 MiB | The editor opens read-only with the notice **This document is larger than 4 MB, so the source editor is read-only.** |
| Word and OpenDocument export | 4 MiB of UTF-8, 60,000 line breaks, 400 `![` sequences | The export fails with **This document is too large to export as rich text.** |

## Rendering limits

| Item | Limit | Behavior when exceeded |
|---|---|---|
| Code block highlighting | 128,000 UTF-16 code units per block | Shown as plain text. |
| Inline math span | 1,000 characters from the opening delimiter, on one line | The delimiter is treated as text. |
| Multi-line display math block | 1,000 lines or 50,000 characters | The block is not treated as math. |
| TeX source per formula | 10,000 characters | The first 120 characters are shown as text followed by `…`, with the class `katex-error` and the tooltip `math source exceeds 10000 characters`. KaTeX is not called. |
| KaTeX macro expansion | `maxExpand: 1000` | KaTeX error, shown as the escaped source. |
| KaTeX element size | `maxSize: 50` | Sizes are capped. |
| Mermaid diagrams per document | 50 | Further diagrams render as code blocks. |
| Mermaid source per diagram | 20,000 characters | The diagram renders as a code block. |
| Wikilink length | 1,024 characters to the closing `]]` | The text is not a wikilink. |
| Frontmatter nesting depth | 8 | `[max depth exceeded]` |
| Frontmatter keys per mapping | 100 | Extra keys are dropped. |
| Frontmatter items per list | 200 | Extra items are dropped. |
| Frontmatter string length | 4,096 characters | Truncated with `…`. |
| Frontmatter key length | 256 characters | Truncated with `…`. |
| Frontmatter values in total | 5,000 | `[budget exceeded]` |
| Frontmatter output in total | 200,000 characters | `[budget exceeded]` |
| `data:` image, per image | 2,000,000 characters | **[image too large]** placeholder. |
| `data:` images, per document | 8,000,000 characters | **[image too large]** placeholder. |

## Local files and images

Local image references are rewritten to `mdpreview-asset://<token>/<reference>` and served by a handler in the app or the Quick Look extension. HTML export reads local images with the same scope root, resolution order, symbolic link rule, file kind check, and real-path check. Export from a document window uses that window's scope root as it was fixed when the window opened. Its own size limits are listed in [Export formats](export-formats.md#html).

| Rule | Value |
|---|---|
| Token | A random lowercase UUID, created once per document window or Quick Look preview and used for all of its renders. The bridge accepts tokens of 16 to 128 characters from `a-z`, `0-9`, `-`. Requests with any other token are refused. |
| Scope root | The document's folder. If a folder named `.obsidian` exists in the document's folder or in one of up to 8 parent folders, the nearest such folder's parent is the scope root instead. The search stops at your home folder or `/`. |
| Resolution | The reference is resolved relative to the document's folder. `.` and `..` segments are resolved as text before the file is opened. In an Obsidian vault, if no file exists at that path, the reference is resolved relative to the vault root instead. Any other failure to open the first path is final: a file that exists but cannot be opened, for example because of its permissions or because it is a symbolic link, does not fall back to the vault root. |
| Refused references | Empty; starting with `/` or `~`; containing a NUL character; resolving, after `..` segments, to a path outside the scope root. The path is percent-decoded once before these checks. Repeated slashes in a Markdown image path are collapsed when the document is rendered, so `![](a//b)` loads `a/b`. A request made to the asset handler directly with an empty segment (`a//b`) is refused. |
| Symbolic links | A reference whose last component is a symbolic link is refused. After opening, the real path of the opened file, taken from the open file itself, must be inside the scope root. It is compared as text with the scope root's real path, recorded when the scope root was fixed, without looking up either path again. |
| File kind | Regular files only. The file is opened without waiting for a writer, so a named pipe, a device, or a folder is refused at once instead of blocking a read. |
| File type | Detected from content. See [Supported file types](supported-file-types.md#local-images). Other content is refused. |
| SVG | Served only to `<img>` elements. |
| Size per file | 16 MiB |
| Total bytes | 64 MiB per handler. Quick Look creates one handler per preview. A document window creates one when it opens and keeps it while the window is open. |
| Concurrent reads | 8 |

- A document window fixes its scope root when it opens. Saving to a different folder, or creating a `.obsidian` folder above the document later, does not change the scope root of the open window or of HTML exports made from it. See [Include images and local files](../how-to/include-images-and-local-files.md).
- A document that has never been saved has no scope root. Its local images do not load in the preview or in HTML export, also after you save it, until you close the window and open the document again.
- Remote images (`http:`, `https:`, `//`) are never loaded.

## Network and navigation

The preview runs in a web view that loads only bundled files.

| Control | Setting |
|---|---|
| Content Security Policy (preview) | `default-src 'none'; img-src data: mdpreview-asset:; style-src 'self' 'unsafe-inline'; font-src 'self'; script-src 'self'; connect-src 'none'; base-uri 'none'; form-action 'none'` |
| Content Security Policy (HTML export) | `default-src 'none'; img-src data:; font-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'` |
| Content rule list | `mdpreview-block-network-v1`: blocks every URL matching `^https?://`. If it cannot be installed, the preview continues with the Content Security Policy only and logs the failure. |
| Page load | Only `preview.html`, with read access limited to the bundle's `web` folder. |
| Navigation | Allowed only to files inside the bundle's `web` folder. Every other navigation is cancelled. |
| New windows | Never created. |
| Links handed to macOS | `http` and `https` with a non-empty host, and `mailto`. URLs containing control characters are refused. Other schemes are refused. |
| Raw HTML | Escaped by the parser (`html: false`). |
| Mermaid | `securityLevel: 'strict'`. Loaded from the bundle only for documents with diagrams. |
| KaTeX | `trust: false`. |
| Settings live preview | Uses a scope folder that does not exist, so it never reads your files. |

## Timeouts

| Operation | Timeout | Result |
|---|---|---|
| Quick Look render | 6 seconds | The preview shows the document as plain monospaced text. |
| Rendering for HTML or PDF export | 15 seconds | The export fails. |
| Explicit save with an open block edit | 1.5 seconds | The save fails with **The document couldn't be saved because a block edit was still being applied.** and **Try saving again in a moment.** The document stays unsaved. |
| Duplicate with an open block edit | 1.5 seconds, from when **Duplicate** is chosen | No copy is made. The alert reads **The document couldn't be duplicated because a block edit was still being applied.** |
| Source editor typing group | 1 second pause | The current typing becomes one undo step. |
| Self-Test live render | 12 seconds | The check fails. |
| Self-Test extension list (`pluginkit`) | 8 seconds | The process is stopped. |
| Quick Look to app handoff | 60 seconds | A pending open request older than this is ignored. |
| `scripts/selftest.sh` Quick Look render | 15 seconds by default (`QLMANAGE_TIMEOUT`) | `qlmanage` is stopped and its output is evaluated. |

Quick Look messages:

| Situation | Text |
|---|---|
| Plain-text fallback with no text to show, for example when the file cannot be read | **This document could not be previewed.** |
| iCloud file not downloaded | **This file is stored in iCloud and is still downloading. Try again in a moment.** The download is started. |
| Render failed or timed out | The document source as 12-point monospaced plain text. |

## Sandbox and entitlements

| Entitlement | App | Extension, release | Extension, debug | Extension, local ad-hoc |
|---|---|---|---|---|
| `com.apple.security.app-sandbox` | no | yes | yes | yes |
| `com.apple.security.files.user-selected.read-only` | no | yes | yes | yes |
| `com.apple.security.network.client` | no | yes | yes | yes |
| `com.apple.security.application-groups` (`group.com.openadviser.mdpreview`) | yes | yes | yes | no |
| `com.apple.security.temporary-exception.files.absolute-path.read-only` (`/`) | no | yes | yes | no |
| `com.apple.security.get-task-allow` | no | no | yes | yes |

| Target | Sandboxed | Hardened runtime | Entitlements file |
|---|---|---|---|
| App | No | Yes | `apple/App/mdpreview.entitlements` |
| Extension, Release build | Yes | Yes | `apple/PreviewExtension/PreviewExtension-release.entitlements` |
| Extension, Debug build | Yes | Yes | `apple/PreviewExtension/PreviewExtension-debug.entitlements` |
| Extension, `scripts/dev-sign-install.sh Debug` | Yes | No (ad-hoc signature) | `apple/PreviewExtension/PreviewExtension-local.entitlements` |

- `network.client` is present because WebKit starts its networking helper process even for local content. Document requests are still blocked by the Content Security Policy and the content rule list.
- The read-only exception for `/` lets the extension read files next to the previewed document. The asset rules above limit what it actually reads.
- `scripts/codesign.sh --config release` adds `com.apple.application-identifier` (`<TEAM_ID>.<bundle ID>`) and `com.apple.developer.team-identifier` to both targets and checks them against each bundle's embedded provisioning profile. See [Scripts](scripts.md#codesignsh).
- The extension is built with `APPLICATION_EXTENSION_API_ONLY = YES`.

## Data MD Preview stores

| Data | Location |
|---|---|
| Settings | `~/Library/Group Containers/group.com.openadviser.mdpreview/settings.json` |
| Pending Quick Look to app request | App Group user defaults, keys `pendingOpenPath` and `pendingOpenTimestamp`. Removed when the app reads it. |
| Last Quick Look surface | Quick Look extension user defaults, keys `lastUsedSurface` and `lastUsedMode`. |
| Onboarding finished | App user defaults, key `com.openadviser.mdpreview.onboardingComplete`. |

MD Preview contains no analytics or telemetry. See [Uninstall](../how-to/uninstall.md) to remove this data.
