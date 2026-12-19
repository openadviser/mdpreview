/**
 * mdpreview host <-> web bridge contract — the SINGLE SOURCE OF TRUTH.
 *
 * Mirrored into Swift (apple/Shared/BridgeContract.swift) by scripts/gen-contract.mjs;
 * ContractTests assert the two never silently diverge. The bundle NEVER references
 * `window.webkit` directly — each platform injects a `window.host` shim and the host
 * calls into `window.mdpreview.*`. That shim is ONE of the two platform seams; the
 * other is the native asset-resolution host service (sibling IO, vault-root walk,
 * data-URI/streaming). Keep this file free of any platform-specific code.
 *
 * LINE-RANGE SEMANTICS (locked, v2): every line range that crosses this bridge —
 * `EditAppliedMessage.startLine/endLine`, `beginBlockEdit(start, end)`,
 * `EditBlockStartedMessage.start/end` — is 0-BASED, END-EXCLUSIVE (`[start, end)`),
 * and counted in FULL-DOCUMENT line numbers (frontmatter included; the renderer
 * applies the frontmatter offset via markdown-it `env`, never the host).
 */

/** Bump on ANY breaking change to the shapes below. Asserted at runtime in host.notifyReady. */
export const SCHEMA_VERSION = 2 as const

export type Appearance = 'light' | 'dark'
export type Interaction = 'reading' | 'editing'
export type Surface = 'rendered' | 'source'
export type FrontmatterMode = 'table' | 'raw' | 'hidden'
export type FlavorPreset = 'smart-superset' | 'github-like' | 'commonmark-strict'

/**
 * Orthogonal view model (v2): what the user is DOING (`interaction`) x what they are
 * LOOKING AT (`surface`). All four combinations are legal; the QL appex is always
 * `{interaction:'reading', …}` (hard read-only, capability-gated).
 */
export interface ViewState {
  interaction: Interaction
  surface: Surface
}

/** What the CURRENT host allows the web layer to do/show. Appex: {false,false,true}. */
export interface HostCapabilities {
  editing: boolean
  export: boolean
  webToolbar: boolean
}

/** Which flavor feature-groups are enabled for a render (composed from app settings). */
export interface FlavorProfile {
  gfm: boolean
  obsidian: boolean
  math: boolean
  mermaid: boolean
  /** Active strict preset, if any (e.g. "github-like" disables Obsidian extensions). */
  preset: FlavorPreset
}

export interface ThemeSpec {
  /** Curated theme id, e.g. "github" | "typeset". */
  id: string
  /** User custom CSS, injected last so it always wins. Empty string when unused. */
  customCss: string
}

export interface RenderSettings {
  frontmatter: FrontmatterMode
  /** Enabled math delimiters; locked default set is `$ $$ \( \[ ` ```math `. */
  mathDelimiters: string[]
}

export interface RenderStats {
  renderMs: number
  bytes: number
  truncated: boolean
  mathCount: number
  mermaidCount: number
}

/**
 * Full output of the pure `renderToHTML()` function — byte-identical in the WKWebView
 * (Path A) and JavaScriptCore (Path B). Mermaid SVG injection is webview-only
 * post-processing and is explicitly NOT part of this result's parity guarantee.
 */
export interface RenderResult {
  /** Rendered preview body HTML (Mermaid blocks are placeholders, injected later). */
  html: string
  /** Source-view body HTML (raw markdown, highlighted) — or escaped <pre> for oversized docs. */
  sourceHtml: string
  /** True iff a ```mermaid block survived; the viewer injects Mermaid only then. */
  needsMermaid: boolean
  /** Mermaid theme resolved for this render (from appearance / curated theme). */
  mermaidTheme: string
  /** Parsed frontmatter properties model (for the Properties panel). */
  properties: Record<string, unknown>
  stats: RenderStats
  /**
   * Normalized sibling-asset references discovered while rewriting the body — the
   * discovery output of `rewriteAssetUrls`. On the primary path the renderer also
   * rewrites each ref to `mdpreview-asset://<token>/<ref>` inline; on the data-URI
   * fallback path (MAS / no broad-read) the host uses THIS list to build the
   * `assetMap`. Populated on both paths (one entry per distinct local ref).
   */
  assetRefs: string[]
}

/**
 * Request sent Native -> Web for a full render. When `preRendered` is present
 * (Path B, JavaScriptCore), the viewer injects it instead of re-parsing `markdown`.
 */
export interface RenderRequest {
  schemaVersion: number
  /** Omitted when `preRendered` is supplied (Path B). */
  markdown?: string
  /** Set by the JSC pre-renderer on the Path B fallback; null on Path A. */
  preRendered: RenderResult | null
  /**
   * Set by the NATIVE host when it truncated the document before hand-off (size cap).
   * The renderer mirrors it into `stats.truncated` so the web layer can surface it.
   */
  inputTruncated: boolean
  view: ViewState
  capabilities: HostCapabilities
  /**
   * Monotonic revision of the host's canonical document buffer. The authoritative
   * staleness key for `editApplied`: the host rejects an edit whose revision no
   * longer matches the buffer. Read-only hosts (appex) always send 0.
   */
  documentRevision: number
  appearance: Appearance
  flavorProfile: FlavorProfile
  theme: ThemeSpec
  settings: RenderSettings
  /** Mermaid theme resolved in Swift before render (Mermaid can't follow prefers-color-scheme). */
  mermaidTheme: string
  /**
   * Per-render authority token. Sibling assets are addressed as
   * `mdpreview-asset://<renderToken>/<encoded-normalized-ref>`; the scheme handler is
   * bound to one preview root + this token and rejects any other token.
   */
  renderToken: string
  /** Data-URI fallback map (ref -> data:URI), used only when broad-read is unavailable. */
  assetMap: Record<string, string>
}

/* ---- Web -> Native messages (window.host.* -> webkit.messageHandlers.mdHost) ---- */

export interface ReadyMessage { type: 'ready'; schemaVersion: number }
export interface RenderedMessage { type: 'rendered'; height: number; hasMermaid: boolean; durationMs: number }
export interface ErrorMessage { type: 'error'; stage: string; message: string }
export interface OpenURLMessage { type: 'openURL'; url: string }
/** User toggled the view in-web (replaces v1 `setMode`). Hosts persist `view.surface` only. */
export interface ModeChangedMessage { type: 'modeChanged'; view: ViewState }
/**
 * A committed block edit. `documentRevision` is the authoritative staleness key,
 * `editId` the idempotency key, `renderToken` the correlation key. `startLine`/
 * `endLine` follow the locked line-range semantics (0-based, end-exclusive,
 * full-document). The host validates bounds/types BEFORE any buffer mutation.
 */
export interface EditAppliedMessage {
  type: 'editApplied'
  editId: string
  renderToken: string
  documentRevision: number
  startLine: number
  endLine: number
  text: string
}
/** A block entered edit state (0-based, end-exclusive, full-document lines). */
export interface EditBlockStartedMessage { type: 'editBlockStarted'; start: number; end: number }
export interface EditBlockCancelledMessage { type: 'editBlockCancelled' }
/** Appex-only affordance: user asked to open the previewed file in the MD Preview app. */
export interface RequestOpenInAppMessage { type: 'requestOpenInApp' }
export interface LogMessage { type: 'log'; level: 'debug' | 'info' | 'warn' | 'error'; message: string }

export type HostMessage =
  | ReadyMessage
  | RenderedMessage
  | ErrorMessage
  | OpenURLMessage
  | ModeChangedMessage
  | EditAppliedMessage
  | EditBlockStartedMessage
  | EditBlockCancelledMessage
  | RequestOpenInAppMessage
  | LogMessage

/** Options for `prepareExportHTML` (minimal in v2; export assembly grows in M2b). */
export interface ExportHTMLOptions {
  /** Keep `data-source-*` attributes in the captured DOM (default false: stripped). */
  includeSourceAttrs?: boolean
}

/**
 * Structured `settleEdits()` result (v1.2 plan P0.8). LITERAL re-declaration of
 * `edit/editcycle.ts`'s `SettleEditsResult` — duplicated on purpose so this
 * contract file stays dependency-free (it is mirrored into Swift by
 * gen-contract.mjs and must never pull in implementation modules); the two
 * shapes are structurally identical and the viewer compiles against both.
 *
 * 'pending' is why this is a union and not a boolean: a commit already in
 * flight when settleEdits is called means the caller (save/detach) must wait
 * on THAT editId's terminal outcome — a boolean would let ⌘S in the ghost
 * window silently write pre-edit bytes (save-boundary rule). The Swift
 * decoder (`WebPreviewHost.settleEditsOutcome`) matches these EXACT status
 * strings; anything else decodes as 'unavailable' (permissive).
 */
export type SettleEditsResult =
  | { status: 'idle' } // nothing open, nothing in flight
  | { status: 'cancelled' } // open edit was clean → cancelled, no post
  | { status: 'posted'; editId: string } // dirty edit was just committed
  | { status: 'pending'; editId: string; phase: 'committing' | 'applying' } // save-boundary rule

/** Native -> Web API surface, present on `window.mdpreview` after `ready`. */
export interface MdPreviewApi {
  renderDocument(req: RenderRequest): void
  setMode(view: ViewState): void
  setAppearance(a: Appearance): void
  applyTheme(theme: ThemeSpec): void
  /**
   * Replace the viewer's markdown cache wholesale and re-render (app editing path).
   * `documentRevision` is the host buffer's NEW authoritative revision; the viewer
   * stores it (state + lastRequest stamp) so every subsequent message that carries a
   * revision (`editApplied`) echoes it. `view` is the host's CURRENT ViewState —
   * stamped onto the re-render request and applied after remount, so a re-render
   * racing a mode switch can never resurrect the stale `lastRequest.view` (the
   * viewer validates it exactly like `validateRenderRequest`: both enums, and an
   * editing interaction requires the last request's `capabilities.editing`).
   * Swift mirror: `applyDocumentText(markdown:documentRevision:view:)`.
   * JS API surface only — no schema bump.
   */
  applyDocumentText(markdown: string, documentRevision: number, view: ViewState): void
  /** Enter block-edit state for `[start, end)` full-document lines (M2a wires the UX). */
  beginBlockEdit(start: number, end: number): void
  /**
   * Capture the rendered preview DOM for export (post-Mermaid, post-fonts). Returned
   * via the `callAsyncJavaScript` promise — no HostMessage involved.
   */
  prepareExportHTML(opts: ExportHTMLOptions): Promise<string>
  /**
   * Settle any open block edit and report the structured convergence state
   * (v1.2 plan P0.8): commit-if-dirty-else-cancel an open edit ('posted' /
   * 'cancelled'), report a commit/apply already in flight ('pending', with the
   * editId the caller must wait on), else 'idle'. Swift mirror:
   * `WebPreviewHost.settleEdits(completion:)` via callAsyncJavaScript (the
   * structured return is decoded; a missing function decodes as 'unavailable').
   * JS API surface only — no schema bump (precedent: applyDocumentText).
   */
  settleEdits(): Promise<SettleEditsResult>
  /**
   * ADVISORY edit-outcome channel (v1.2 plan P0.2): the host validator's
   * verdict for a posted `editApplied`. It is a second callAsyncJavaScript RACING
   * the apply push, so the viewer only feeds `role="status"` text from it and
   * NEVER gates state (ghost disposal / queued-open drop gate on documentRevision
   * comparison instead). Outcome strings are EXACTLY the four the Swift side
   * sends. Swift guards `typeof window.mdpreview.notifyEditOutcome === 'function'`
   * (bundle drift). JS API surface only — no schema bump.
   */
  notifyEditOutcome(editId: string, outcome: 'applied' | 'rejected' | 'duplicate' | 'failed'): void
}

/** Portable Web -> Native shim each platform injects as `window.host`. */
export interface HostShim {
  notifyReady(msg: ReadyMessage): void
  notifyRendered(msg: RenderedMessage): void
  notifyError(msg: ErrorMessage): void
  openExternal(url: string): void
  notifyModeChanged(view: ViewState): void
  notifyEditApplied(msg: EditAppliedMessage): void
  notifyEditBlockStarted(start: number, end: number): void
  notifyEditBlockCancelled(): void
  requestOpenInApp(): void
  log(level: LogMessage['level'], message: string): void
}

declare global {
  interface Window {
    mdpreview?: MdPreviewApi
    host?: HostShim
  }
}
