/**
 * Edit-block state machine — PURE decision helpers for the live-preview
 * click-to-edit flow (v1.1 plan, M1a; M2a wires them to the DOM). No DOM, no
 * window, no network: every function here is deterministic decision logic the
 * viewer calls around its textarea swap.
 *
 * LINE-RANGE SEMANTICS (locked, host-contract header): every start/end below is
 * 0-BASED, END-EXCLUSIVE (`[start, end)`), FULL-DOCUMENT line numbers — exactly
 * the `data-source-start`/`data-source-end` attributes the renderer emits.
 */
import type { EditAppliedMessage, HostCapabilities, ViewState } from '../bridge/host-contract'
import { DEFAULT_MAX_BYTES } from '../source/sourceview'
import { refusalForCycle, type EditCycle } from './editcycle'

/**
 * Size cap for rendered-surface (live-preview) editing — mirrors the sourceview
 * oversize cap: above it the app disables editing+rendered and offers
 * editing+source (native NSTextView) only (locked decision).
 */
export const SIZE_CAP_LIVE_PREVIEW = DEFAULT_MAX_BYTES

/** The {@link beginEditRefusal} reason for a document above {@link SIZE_CAP_LIVE_PREVIEW}. */
export const REFUSAL_SIZE_CAP = 'document exceeds the live-preview size cap'

/** Charset/length rule shared with the render token (`RENDER_TOKEN_RE`, F6). */
const EDIT_ID_RE = /^[a-z0-9-]{16,128}$/

/** The one open block edit (the viewer holds at most one at a time). */
export interface ActiveBlockEdit {
  /** Idempotency key for the resulting `editApplied` (host de-dupes on it). */
  editId: string
  startLine: number
  endLine: number
  /** The block's original source (the textarea's `.value` seed, via sliceBlock). */
  originalText: string
}

/** Correlation/staleness keys stamped onto a commit (from the last validated render). */
export interface EditCommitContext {
  renderToken: string
  documentRevision: number
}

/** Result of a commit/cancel transition — both END the edit. */
export interface EditTransition {
  /** The next active-edit state: always null (one edit at a time, always closed). */
  activeEdit: null
  /** The exact `editApplied` payload to post, or null when nothing must be posted. */
  message: EditAppliedMessage | null
}

/**
 * Extract the source text of the block covering lines `[startLine, endLine)`.
 * Tolerant: out-of-range bounds are clamped, an empty/inverted range yields ''.
 * Line breaks INSIDE the block are preserved verbatim (CRLF-faithful); the final
 * line's terminator is excluded — the returned text is the block's line CONTENT,
 * the natural textarea seed — and a last line without a trailing newline still
 * counts as a full line.
 */
export function sliceBlock(markdown: string, startLine: number, endLine: number): string {
  if (!Number.isInteger(startLine) || !Number.isInteger(endLine)) return ''
  // Offsets of each line start. A `\n` at EOF terminates the last line rather
  // than opening an empty extra one.
  const starts: number[] = markdown.length === 0 ? [] : [0]
  for (let i = 0; i < markdown.length - 1; i++) {
    if (markdown.charCodeAt(i) === 10 /* \n */) starts.push(i + 1)
  }
  const lineCount = starts.length
  const start = Math.max(0, startLine)
  const end = Math.min(lineCount, endLine)
  if (start >= end) return ''
  const from = starts[start]
  const to = end < lineCount ? starts[end] : markdown.length
  return markdown.slice(from, to).replace(/\r?\n$/, '')
}

/**
 * Mint an edit id: lowercase hex under the render-token charset rules (F6 —
 * `[a-z0-9-]`, 16–128 chars), so hosts can validate both keys with one regex.
 * Crypto-random when the runtime provides it (WKWebView and Node do).
 */
export function makeEditId(): string {
  const bytes = new Uint8Array(16)
  if (typeof globalThis.crypto?.getRandomValues === 'function') {
    globalThis.crypto.getRandomValues(bytes)
  } else {
    for (let i = 0; i < bytes.length; i++) bytes[i] = Math.floor(Math.random() * 256)
  }
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')
  const id = `edit-${hex}`
  // Constructed to conform; the assertion keeps the invariant honest under change.
  return EDIT_ID_RE.test(id) ? id : hex
}

/**
 * May a block edit begin? Requires the editing interaction ON the rendered
 * surface, the host's `editing` capability (strict boolean — capabilities cross
 * the untyped bridge), and no other edit already open (one at a time).
 */
export function canBeginEdit(
  view: ViewState,
  capabilities: HostCapabilities,
  activeEdit: ActiveBlockEdit | null,
): boolean {
  return (
    view.interaction === 'editing' &&
    view.surface === 'rendered' &&
    capabilities.editing === true &&
    activeEdit === null
  )
}

/**
 * Commit transition: close the edit and produce the EXACT `editApplied` payload —
 * `editId` (idempotency), `renderToken` (correlation), `documentRevision`
 * (authoritative staleness key) and the locked `[startLine, endLine)` range. The
 * host validates bounds/types BEFORE any buffer mutation; this helper never
 * decides validity.
 */
export function editCommit(
  active: ActiveBlockEdit,
  context: EditCommitContext,
  text: string,
): EditTransition {
  return {
    activeEdit: null,
    message: {
      type: 'editApplied',
      editId: active.editId,
      renderToken: context.renderToken,
      documentRevision: context.documentRevision,
      startLine: active.startLine,
      endLine: active.endLine,
      text,
    },
  }
}

/** Cancel transition: close the edit, post nothing, mutate nothing. */
export function editCancel(_active: ActiveBlockEdit | null): EditTransition {
  return { activeEdit: null, message: null }
}

/**
 * Is a commit a no-op (text unchanged from the seed)? M2a routes a no-op commit
 * through {@link editCancel} so an untouched block never dirties the document or
 * forces a whole-document re-render.
 */
export function isNoopCommit(active: ActiveBlockEdit, text: string): boolean {
  return text === active.originalText
}

/**
 * Size-cap gate: live-preview (rendered-surface) editing is available only up to
 * {@link SIZE_CAP_LIVE_PREVIEW} UTF-8 bytes. Invalid lengths (negative/NaN) fail
 * safe to unavailable.
 */
export function livePreviewAvailable(byteLength: number): boolean {
  return Number.isFinite(byteLength) && byteLength >= 0 && byteLength <= SIZE_CAP_LIVE_PREVIEW
}

/** A validated block source range (locked semantics: 0-based, end-exclusive). */
export interface BlockRange {
  start: number
  end: number
}

/**
 * The `beginBlockEdit(start, end)` argument constraint — integers, `start >= 0`,
 * `end > start` (an empty range addresses no block). Returns the human-readable
 * refusal, or null when the range is well-formed. Existence of a block WITH that
 * exact range is the DOM glue's job; this helper never decides that.
 */
export function blockEditRangeError(start: unknown, end: unknown): string | null {
  if (
    typeof start !== 'number' || !Number.isSafeInteger(start) ||
    typeof end !== 'number' || !Number.isSafeInteger(end)
  ) {
    return 'line range must be safe integers'
  }
  if (start < 0) return 'startLine must be >= 0'
  if (end <= start) return 'endLine must be greater than startLine'
  return null
}

/**
 * Parse the renderer's `data-source-start` / `data-source-end` attribute strings
 * into a validated {@link BlockRange}. Strict: plain non-negative decimals only
 * (exactly what source-map.ts emits) — anything else (missing attr, sign, blank,
 * fraction, inverted/empty range) yields null and the block is simply not editable.
 */
export function parseBlockRange(
  startAttr: string | null | undefined,
  endAttr: string | null | undefined,
): BlockRange | null {
  if (typeof startAttr !== 'string' || typeof endAttr !== 'string') return null
  if (!/^\d{1,9}$/.test(startAttr) || !/^\d{1,9}$/.test(endAttr)) return null
  const start = Number(startAttr)
  const end = Number(endAttr)
  return blockEditRangeError(start, end) === null ? { start, end } : null
}

/**
 * Why a begin-edit attempt must be refused, or null when it may proceed. The
 * reason-carrying superset of {@link canBeginEdit} + {@link livePreviewAvailable}:
 * with no pending apply, `beginEditRefusal(...) === null` iff
 * `canBeginEdit(...) && livePreviewAvailable(...)` (unit-asserted), but each
 * refusal names its cause so the viewer can log/report it.
 *
 * `documentApplyPending` (C3#5) is the viewer's in-flight `applyDocumentText`
 * latch: while a wholesale document re-render is pending, a new edit would open
 * against pane DOM that is about to be replaced (and commit against text that is
 * about to change), so it is refused outright. Checked FIRST — the latch is a
 * global gate that outranks every per-edit condition.
 */
export function beginEditRefusal(
  view: ViewState,
  capabilities: HostCapabilities,
  activeEdit: ActiveBlockEdit | null,
  byteLength: number,
  documentApplyPending = false,
): string | null {
  if (documentApplyPending) return 'documentApplyPending'
  if (activeEdit !== null) return 'a block edit is already open'
  if (view.interaction !== 'editing' || view.surface !== 'rendered') {
    return 'block editing requires the editing interaction on the rendered surface'
  }
  if (capabilities.editing !== true) return 'editing capability not granted'
  if (!livePreviewAvailable(byteLength)) return REFUSAL_SIZE_CAP
  return null
}

/**
 * EditCycle-aware begin gate (v1.2 plan P0.2): {@link beginEditRefusal} composed
 * with the cycle gate. The cycle outranks every per-edit condition for the same
 * reason `documentApplyPending` did — a commit in flight or an imminent
 * wholesale re-render invalidates ANY edit that would open now — but unlike the
 * old latch it covers the committing window BEFORE the host push arrives (the
 * Bug #1 silent-drop gap). Checked FIRST; the refusal string names the phase
 * ({@link refusalForCycle}). Additive: `beginEditRefusal` keeps its exact
 * signature (viewer-entry.ts compiles against it); the hub migrates callers to
 * this wrapper and retires the boolean latch.
 */
export function beginEditRefusalForCycle(
  view: ViewState,
  capabilities: HostCapabilities,
  activeEdit: ActiveBlockEdit | null,
  byteLength: number,
  cycle: EditCycle,
): string | null {
  const busy = refusalForCycle(cycle)
  if (busy !== null) return busy
  return beginEditRefusal(view, capabilities, activeEdit, byteLength, false)
}

/** What settling / a commit request must do to the (possibly absent) open edit. */
export type SettleAction = 'none' | 'commit' | 'cancel'

/**
 * The settle semantics locked in the plan — commit-if-dirty-else-cancel: an open
 * edit must never cross a re-render boundary, an untouched one must never dirty
 * the document ({@link isNoopCommit} routes it through the cancel path).
 */
export function settleDecision(active: ActiveBlockEdit | null, currentText: string): SettleAction {
  if (active === null) return 'none'
  return isNoopCommit(active, currentText) ? 'cancel' : 'commit'
}

/**
 * Initial `rows` for the swap textarea — one row per seeded line (the DOM glue
 * additionally grows the height to `scrollHeight` on input, so this only has to
 * be a sane starting size, never a cap).
 */
export function textareaRowCount(text: string): number {
  if (text.length === 0) return 1
  let rows = 1
  for (let i = 0; i < text.length; i++) {
    if (text.charCodeAt(i) === 10 /* \n */) rows += 1
  }
  return rows
}
