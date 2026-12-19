# Settings

MD Preview has one settings window, titled **MD Preview**. It opens when you launch the app. It has four tabs, in this order: **General**, **Markdown**, **Theme**, **Status**.

Every tab except **Status** shows a **Live preview** pane that renders a sample document with the current settings. Changes are saved as soon as you make them. There is no Save or Apply button.

For tasks, see [Customize appearance](../how-to/customize-appearance.md) and [Install and enable Quick Look](../how-to/install-and-enable-quick-look.md). For the syntax each feature group controls, see [Markdown syntax](markdown-syntax.md).

## General tab

| Section | Control | Values (stored value) | Default | JSON key |
|---|---|---|---|---|
| **Frontmatter** | **YAML frontmatter** (pop-up menu) | **Properties table** (`table`), **Show raw** (`raw`), **Hidden** (`hidden`) | **Properties table** | `frontmatter` |
| **Default reading surface** | **Open new previews in** (segmented control) | **Rendered** (`rendered`), **Source** (`source`) | **Rendered** | `defaultReadingSurface` |
| **Setup** | **Show Enable / Onboarding Guide…** (button) | Opens the onboarding sheet. | | |
| (none) | **Reset All Settings to Defaults** (button) | Restores every setting in this table and on the **Markdown** and **Theme** tabs. | | |

The caption under **Open new previews in** reads: **A preview also remembers the last surface you toggled to.** See [Reading surface](#reading-surface).

The footer shows **MD Preview** followed by the version and, in parentheses, the build number.

## Markdown tab

### Preset

**Flavor preset** (radio group). JSON key `flavorPreset`. Default **Smart Superset (CommonMark + GFM + Obsidian)**.

| Option | Stored value | Sets GFM | Sets Obsidian |
|---|---|---|---|
| **Smart Superset (CommonMark + GFM + Obsidian)** | `smart-superset` | on | on |
| **GitHub-like (strict — Obsidian off)** | `github-like` | on | off |
| **CommonMark Strict** | `commonmark-strict` | off | off |

Choosing a preset changes only the GFM and Obsidian toggles. It does not change **Math (KaTeX)** or **Diagrams (Mermaid)**. Changing a toggle afterwards does not change the selected preset. The renderer uses the four toggles; the preset value itself does not affect rendering.

### Feature groups

| Toggle | Default | JSON key |
|---|---|---|
| **GitHub Flavored Markdown (tables, task lists, strikethrough)** | on | `gfm` |
| **Obsidian basics (callouts, ==highlight==, wikilinks, embeds)** | on | `obsidian` |
| **Math (KaTeX)** | on | `math` |
| **Diagrams (Mermaid)** | on | `mermaid` |

The GFM toggle controls tables, strikethrough, bare-URL links, footnotes, task lists, and definition lists. With it off, as with the **CommonMark Strict** preset, that syntax is shown as plain CommonMark text. See [Markdown syntax](markdown-syntax.md#feature-groups).

### Math delimiters

The section is disabled while **Math (KaTeX)** is off. JSON key `mathDelimiters`, an array of the stored tokens.

| Toggle | Stored token | Default | Can be turned off |
|---|---|---|---|
| **Inline  $ … $** | `$` | on | No |
| **Display  $$ … $$** | `$$` | on | No |
| **Inline  \\( … \\)** | `\(` | on | Yes |
| **Display  \\[ … \\]** | `\[` | on | Yes |
| **Fenced  ```math** | ` ```math ` | on | Yes |

## Theme tab

| Section | Control | Values (stored value) | Default | JSON key |
|---|---|---|---|---|
| **Theme** | **Curated theme** (pop-up menu) | **GitHub** (`github`), **Classic Typeset** (`typeset`) | **GitHub** | `themeId` |
| **Custom CSS** | Text editor | Any text | empty | `customCss` |
| (none) | **Reset Theme & Custom CSS** (button) | Restores **Curated theme** and **Custom CSS** only. | | |

The caption above the editor reads: **Injected last, so it always overrides the curated base. Invalid CSS never breaks the preview; remote url()/@import are blocked by CSP.**

Stylesheet order in the preview: `base.css`, `katex.min.css` (only when the document has math), the curated theme, then custom CSS. Both themes follow the system light or dark appearance.

### CSS custom properties

`base.css` defines these variables on `:root`, and the curated theme overrides some of them. Custom CSS can override any of them.

| Variable | Purpose |
|---|---|
| `--md-font-body` | Body font stack |
| `--md-font-mono` | Code font stack |
| `--md-font-size` | Base font size |
| `--md-line-height` | Body line height |
| `--md-max-width` | Maximum content width |
| `--md-pad` | Page padding |
| `--md-bg` | Page background |
| `--md-fg` | Text color |
| `--md-fg-muted` | Secondary text color |
| `--md-border` | Borders and rules |
| `--md-link` | Link color |
| `--md-code-bg` | Code background |
| `--md-code-fg` | Code text color |
| `--md-surface` | Background of raised elements |
| `--md-mark-bg` | Highlight (`==text==`) background |
| `--md-mark-fg` | Highlight text color |
| `--md-tag-bg` | Tag background |
| `--md-tag-fg` | Tag text color |
| `--md-callout-accent` | Default callout accent |
| `--md-table-stripe` | Alternate table row background |
| `--hl-comment`, `--hl-keyword`, `--hl-string`, `--hl-number`, `--hl-title`, `--hl-builtin`, `--hl-attr`, `--hl-tag` | Syntax highlighting colors |

The root element carries the class `appearance-light` or `appearance-dark` to match the current appearance. Class names for rendered elements are listed in [Markdown syntax](markdown-syntax.md#output-class-names).

## Status tab

The self-test runs when the tab first opens. Before a result is available, the title is **Self-Test**. After a run, the title shows the overall result: **Everything looks good**, **Working, with warnings**, or **Action needed**. **Run Self-Test** is always shown. After a run, the tab lists one row per check, and the footer shows the app version, build, and macOS version, with the buttons **Enable Guide** and **Copy Diagnostics**.

| Check | What it reports |
|---|---|
| **Extension registered** | Whether `com.openadviser.mdpreview.PreviewExtension` is registered with Quick Look. |
| **Extension enabled** | Whether the extension is switched on in System Settings. |
| **Markdown UTI conflicts** | Other Quick Look extensions that claim Markdown or broad text types. |
| **Settings sync (App Group)** | Whether the shared settings container is available. |
| **Bundle integrity** | Whether the embedded web bundle's `manifest.json` is readable, its version matches the app version, and every listed asset is present with the expected SHA-256 hash. |
| **Live render (offline)** | Whether a sample document renders offline. Times out after 12 seconds. |
| **No-network defense** | Whether the web view blocks network requests. |
| **macOS version** | The running macOS version. |

Each check has one of the statuses pass, warn, fail, or info. The command-line equivalent is `scripts/selftest.sh`; see [Scripts](scripts.md#selftestsh).

## Onboarding sheet

The sheet opens on first launch and from **Show Enable / Onboarding Guide…** or **Enable Guide**.

- Title **Enable MD Preview**, subtitle **A quick one-time setup for Quick Look previews.**
- Status line: **Checking status…**, **Enabled**, **Registered — not yet enabled**, or **Not yet enabled**.
- Settings path shown: **System Settings › General › Login Items & Extensions › Quick Look** on macOS 15 and later, or **System Settings › Privacy & Security › Extensions › Quick Look** on macOS 13 and 14. The sheet shows the path for the running macOS version, and so do the self-test messages.
- Buttons: **Open Quick Look Settings**, **Check Again**, **Run Self-Test**, **Done**.
- When other Quick Look extensions are installed, a list titled **Other preview extensions detected** names them.

The flag `com.openadviser.mdpreview.onboardingComplete` in the app's user defaults records that onboarding finished.

## Sync warning banner

An orange banner appears at the top of the **General**, **Markdown**, and **Theme** tabs when changes may not reach Quick Look.

| Title | Cause |
|---|---|
| **Settings aren’t shared with Quick Look** | The App Group container is unavailable. Quick Look uses built-in defaults. |
| **Last change couldn’t be saved** | Writing the settings file failed. Quick Look may still use the previous settings. |

## Reading surface

| Window | Surface used when it opens |
|---|---|
| Quick Look preview | The surface you last chose with the Quick Look **Rendered** or **Source** button. If you have never toggled in Quick Look, **Open new previews in**. |
| App document window | Always **Open new previews in**, in **Reading** mode. |

The last Quick Look choice is stored in the Quick Look extension's own user defaults under `lastUsedSurface` (and the older key `lastUsedMode`). **Reset All Settings to Defaults** does not clear it.

## When settings take effect

| Where | When |
|---|---|
| Quick Look | The extension reads the settings file at the start of every preview. |
| Settings **Live preview** | Immediately. |
| App document windows | When the document is opened. Edits do not re-read settings. HTML and PDF export re-render with the current settings only when the window shows the **Source** surface, is in dark appearance, or has changes not yet rendered; the window then keeps those settings. HTML export always inlines the current theme and custom CSS. |

## Storage

Settings are stored as JSON in the shared App Group container:

```
~/Library/Group Containers/group.com.openadviser.mdpreview/settings.json
```

The app writes this file and the Quick Look extension reads it. The file is created on the first change. Until then, defaults apply.

Default content:

```json
{
  "customCss" : "",
  "defaultMode" : "preview",
  "defaultReadingSurface" : "rendered",
  "flavorPreset" : "smart-superset",
  "frontmatter" : "table",
  "gfm" : true,
  "math" : true,
  "mathDelimiters" : [
    "$",
    "$$",
    "\\(",
    "\\[",
    "```math"
  ],
  "mermaid" : true,
  "obsidian" : true,
  "themeId" : "github",
  "version" : 2
}
```

| Key | Type | Notes |
|---|---|---|
| `version` | number | Schema version. Currently `2`. |
| `themeId` | string | `github` or `typeset`. Any other value reads as `github`. |
| `customCss` | string | |
| `flavorPreset` | string | `smart-superset`, `github-like`, or `commonmark-strict`. |
| `gfm`, `obsidian`, `math`, `mermaid` | boolean | |
| `frontmatter` | string | `table`, `raw`, or `hidden`. |
| `defaultReadingSurface` | string | `rendered` or `source`. |
| `defaultMode` | string | Older key kept for compatibility: `preview` or `source`. Written with every save. Read only when `defaultReadingSurface` is missing or invalid. |
| `mathDelimiters` | array of strings | Tokens from the delimiter table. Unknown tokens are dropped. `$` and `$$` are always added back. An empty or fully invalid list reads as all five. |

Reading is tolerant per key: a missing, mistyped, or unknown value falls back to that key's default and leaves the other keys unchanged. An unreadable file reads as all defaults.
