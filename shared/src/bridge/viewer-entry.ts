/**
 * The viewer — always loaded by `preview.html` (Path A and Path B). It owns all DOM
 * work: installs the host shim, exposes `window.mdpreview` (MdPreviewApi), injects the
 * rendered bodies, wires the in-content Rendered/Source toggle (when the host grants
 * `webToolbar`), applies theme/appearance, lazily runs Mermaid, intercepts link clicks,
 * and drives the ready/rendered handshake.
 *
 * Rendering itself is delegated: on Path A the viewer dynamically injects
 * `renderer.bundle.js` (a <script> appended + awaited) and then calls
 * `globalThis.mdpreviewRenderer.renderToHTML`; on Path B it injects the pre-rendered
 * `req.preRendered` and never loads the renderer. This file never STATICALLY imports the
 * renderer, so the always-loaded viewer bundle stays small.
 */
import { installHostShim, isAllowedExternalUrl } from './host-shim'
import { injectMermaid } from '../mermaid/inject'
import { stripSourceAttributes, stripEditingChrome } from '../export/strip'
import { utf8ByteLength } from '../core/bytes'
import {
  sliceBlock,
  makeEditId,
  editCommit,
  canBeginEdit,
  beginEditRefusalForCycle,
  REFUSAL_SIZE_CAP,
  blockEditRangeError,
  parseBlockRange,
  settleDecision,
  textareaRowCount,
  type ActiveBlockEdit,
  type BlockRange,
  type EditCommitContext,
} from '../edit/blockedit'
import {
  IDLE_CYCLE,
  beginCommit,
  beginApply,
  complete as completeCycleStep,
  cycleIsIdle,
  pendingSettleForCycle,
  type EditCycle,
  type CycleStep,
} from '../edit/editcycle'
import { diffBlocks, containsMermaid } from '../edit/dompatch'
import {
  isOpaqueAtom,
  resolveSourceLineByOrdinal,
  alignWithinLine,
  lineStartOffset,
  caretFallback,
  ALIGN_MAX_CHARS,
} from '../edit/caretmap'
import {
  SCHEMA_VERSION,
  type RenderRequest,
  type RenderResult,
  type ViewState,
  type Interaction,
  type Surface,
  type HostCapabilities,
  type Appearance,
  type ThemeSpec,
  type FlavorPreset,
  type FrontmatterMode,
  type ExportHTMLOptions,
  type SettleEditsResult,
  type MdPreviewApi,
  type HostShim,
} from './host-contract'

declare global {
  // eslint-disable-next-line no-var
  var mdpreviewRenderer:
    | {
        /** P0.6: the second arg is renderer-entry's RenderOptions ({source?: boolean}) —
         *  a FUNCTION argument, never a RenderRequest field (contract shapes untouched). */
        renderToHTML(req: RenderRequest, opts?: { source?: boolean }): RenderResult
      }
    | undefined
}

interface ViewerState {
  host: HostShim
  result: RenderResult | null
  view: ViewState
  capabilities: HostCapabilities
  /**
   * Read-only markdown cache — the exact source of the LAST render, replaced wholesale
   * on every render (never independently mutated). Block-edit textarea seeding (M2a)
   * reads from here via `.value`, so document text never round-trips through innerHTML.
   */
  markdown: string
  /** The last VALIDATED request — `applyDocumentText` re-renders with its params. */
  lastRequest: RenderRequest | null
  /**
   * The host buffer revision of the last validated render — stamped by
   * `applyDocumentText` so every subsequent revision-carrying message echoes it.
   */
  documentRevision: number
  appearance: Appearance
  mermaidTheme: string
  mermaidRendered: boolean
  /**
   * Monotonic render/appearance generation (F5). Bumped on every new render and on every
   * appearance change that resets the Mermaid placeholders. A Mermaid run captures the
   * generation+theme it started with and may only commit `mermaidRendered` if both still
   * match at completion; a stale run is discarded and re-run for the current generation.
   */
  generation: number
  previewEl: HTMLElement | null
  sourceEl: HTMLElement | null
  /** The ONE open block edit (locked: at most one at a time), or null. */
  activeEdit: ActiveBlockEdit | null
  /**
   * The ONE commit/apply cycle (P0.2) — replaces the old `documentApplyPending`
   * boolean latch, which was set only when the host's re-push ARRIVED and left
   * the "commit posted, apply not yet arrived" window ungated (Bug #1's silent
   * drop). All transitions go through {@link stepCycle}; `→ idle` goes through
   * {@link completeCycleNow} so the idle waiters/queue always observe it.
   */
  cycle: EditCycle
  /**
   * Top-level block outerHTML strings of the LAST mounted/patched `result.html`,
   * parsed via `<template>` at render time (A1) — the `prev` side of the next
   * apply-cycle diff. RENDERER OUTPUT ONLY (never live DOM — Mermaid/KaTeX
   * mutate the live pane); null until the first successful mount.
   */
  prevBlocks: string[] | null
  /** The ONE committed ghost (A2) awaiting reconvergence, or null. */
  ghost: CommittedGhost | null
  /** The ONE queued click-through (A3, depth 1 — a newer click replaces it). */
  queuedOpen: QueuedBlockOpen | null
  /**
   * P0.6: the source pane's DOM predates the current revision (an apply-cycle
   * render skipped `renderSource` because the pane was hidden). Only host- or
   * toolbar-DRIVEN surface switches re-render it (re-entrancy rule: the render path
   * must only MARK stale — a synchronous re-render from inside a render call
   * stack would be re-entrant).
   */
  sourcePaneStale: boolean
}

const state: ViewerState = {
  host: undefined as unknown as HostShim,
  result: null,
  view: { interaction: 'reading', surface: 'rendered' },
  capabilities: { editing: false, export: false, webToolbar: false },
  markdown: '',
  lastRequest: null,
  documentRevision: 0,
  appearance: 'light',
  mermaidTheme: 'default',
  mermaidRendered: false,
  generation: 0,
  previewEl: null,
  sourceEl: null,
  activeEdit: null,
  cycle: IDLE_CYCLE,
  prevBlocks: null,
  ghost: null,
  queuedOpen: null,
  sourcePaneStale: false,
}

let toolbarBuilt = false
let linkInterceptionBound = false
let blockEditInterceptionBound = false
let mermaidInFlight: Promise<void> | null = null

/* ------------------------------ block edit (M2a/v1.2) ----------------------- */

let settleOpenBlockEditCalls = 0

/**
 * Structural view of the swap textarea (not HTMLTextAreaElement) so the Node
 * settle/ghost tests can inject fakes through `__testing` without a DOM. Every
 * member beyond `value`/`replaceWith` is OPTIONAL and duck-typed at the call
 * site — the ghost conversion (A2) and IME force-blur (B5) probe with `typeof`
 * before touching them, exactly like the existing `focus` duck-typing.
 */
interface BlockEditTextareaLike {
  value: string
  replaceWith(...nodes: unknown[]): void
  readOnly?: boolean
  blur?(): void
  focus?(options?: { preventScroll?: boolean }): void
  setAttribute?(name: string, value: string): void
  classList?: { add(...tokens: string[]): void }
  getBoundingClientRect?(): { top: number }
}

/** Structural view of the restore/focus-return element (duck-typed like above). */
interface RestoreTargetLike {
  focus?(options?: { preventScroll?: boolean }): void
  removeAttribute?(name: string): void
}

/**
 * The live DOM handle of the open edit. `original` is what the swap displaced:
 * the block ELEMENT in 'swap-element' mode, or the `<li>`'s recorded child list
 * in 'swap-children' mode (P0.1 — a bare textarea may never replace an
 * `<li>`: the item stays in the tree, its children are swapped, and the
 * bullet/number marker stays visible). The textarea's CURRENT `.value` is the
 * only text source. `topLevelIndex` is the ghost's paneIndex (A1 force-replace
 * coordinate); `focusReturn` is the element carrying the transient
 * `tabindex="-1"` stamp (removed on close/restore — P0.4).
 */
interface BlockEditSwapDom {
  textarea: BlockEditTextareaLike
  original: unknown
  mode?: 'swap-element' | 'swap-children'
  topLevelIndex?: number
  focusReturn?: unknown
}

/**
 * The committed ghost (A2): on a dirty commit the textarea is NOT restored to
 * the stale block — it becomes this inert placeholder (readOnly, aria-busy,
 * `.mdpreview-ghost`) until the apply cycle reconverges the pane. DISTINCT from
 * ActiveBlockEdit on purpose: the settle invariant is about MUTABLE edits, so
 * `settleOpenBlockEdit` must see none while a ghost is pending.
 */
interface CommittedGhost {
  node: BlockEditTextareaLike
  /** Index of the ghost's TOP-LEVEL block among `previewEl.children` — the patch
   *  FORCE-REPLACES this pane even when prev/next blocks compare equal
   *  (rejected-edit reconvergence re-pushes the SAME revision/content). */
  paneIndex: number
  editId: string
  /** documentRevision the commit was minted against. Disposal is driven by pane
   *  replacement carrying ARRIVING CONTENT (patch force-replace / mountContent /
   *  fallback) and NEVER by the advisory notifyEditOutcome channel,
   *  which races the apply push. Revision-less repaints (setAppearance re-theme,
   *  mermaid wholesale repopulate) RE-SEAT the ghost instead —
   *  plan A2's gate: only content newer than this revision may retire it. */
  armedAtRevision: number
  /** Bounded restore (shared convergence bound): against the never-arrives cases
   *  (buildDocumentTextRequest error, host not ready/nil doc, callAsyncJavaScript
   *  failure, window closed) — restore the original, announce, cycle → idle. */
  restoreTimer: ReturnType<typeof setTimeout>
  original: unknown
  mode: 'swap-element' | 'swap-children'
  focusReturn: unknown
}

/**
 * A3 queued click-through: element reference + click coords (NEVER a line
 * range — line numbers shift under the apply; the re-stamped live attrs are
 * re-read at fire time). `wasTopLevel`/`prevTopLevelIndex` feed the
 * queued-open remap rule: a queued TOP-LEVEL element inside a replaced block is relocated
 * via the patch's indexMap; a nested one has no stable identity and is dropped.
 */
interface QueuedBlockOpen {
  element: Element
  clientX: number
  clientY: number
  expectedRevisionAtLeast: number
  wasTopLevel: boolean
  prevTopLevelIndex: number
}

let blockEditDom: BlockEditSwapDom | null = null
/** Re-entrancy latch: swapping/removing the textarea below fires its own blur. */
let blockEditClosing = false
/** IME (B5): a composition session is active on the open edit's textarea. */
let blockEditComposing = false
/** IME (B5): a blur landed mid-composition — the commit is deferred to compositionend. */
let blockEditPendingBlurCommit = false
/** A1/A3: mermaid-reset mode + queue arming both depend on whether the pane was
 *  last populated by a patch (surgical resets) or a remount (wholesale resets). */
let lastRenderWasPatch = false
/** A3: an export capture is serializing the pane — drop the queue, refuse arming. */
let exportInFlight = false

/**
 * ONE shared convergence bound (plan P0.2/A2): the cycle's `→ idle` timeout,
 * the ghost's restore timer, and the export capture's idle wait all use it —
 * they bound the same physical event (the apply cycle's render landing).
 */
export const EDIT_CONVERGENCE_TIMEOUT_MS = 10_000
let convergenceTimeoutMs = EDIT_CONVERGENCE_TIMEOUT_MS

/* ------------------------------ EditCycle glue (P0.2) ----------------------- */

/**
 * Apply a pure {@link CycleStep} to the live state. A non-null `error` is a
 * PROTOCOL VIOLATION (the machine kept its prior state): logged, never thrown —
 * the caller's action still proceeds (e.g. an illegal beginCommit still posts;
 * the revision gates downstream keep correctness, the log keeps honesty).
 */
function stepCycle(step: CycleStep, context: string): void {
  if (step.error !== null) {
    state.host.log('error', `editcycle: ${context}: ${step.error}`)
  }
  state.cycle = step.next
  updateRootAriaLive()
}

/** Waiters parked on the next `→ idle` edge (export capture, settleEdits). */
let cycleIdleWaiters: Array<() => void> = []

/** Bounded `→ idle` timer for the CURRENT apply render (cleared on completion). */
let cycleTimeout: ReturnType<typeof setTimeout> | null = null

function clearCycleTimeout(): void {
  if (cycleTimeout !== null) {
    clearTimeout(cycleTimeout)
    cycleTimeout = null
  }
}

/**
 * The ONE `→ idle` edge (render complete — success OR error — bounded timeout,
 * or ghost-timeout restore). Idempotent like the pure `complete()`: a late
 * timer after natural completion is normal, never a bug. Releases the idle
 * waiters so `prepareExportHTML`/`settleEdits` observe every completion path.
 */
function completeCycleNow(context: string): void {
  clearCycleTimeout()
  if (!cycleIsIdle(state.cycle)) {
    stepCycle(completeCycleStep(state.cycle), context)
  }
  const waiters = cycleIdleWaiters
  cycleIdleWaiters = []
  for (const waiter of waiters) waiter()
}

/**
 * Park until the cycle's next `→ idle` edge, or reject with a DISTINCT timeout
 * error (same bounded semantics the pre-cycle apply-settle waiter had): a
 * commit whose apply never arrives must fail the caller loudly rather than
 * hand out stale state or hang forever.
 */
function waitForCycleIdle(timeoutError: string): Promise<void> {
  return new Promise((resolve, reject) => {
    const waiter = (): void => {
      clearTimeout(timer)
      resolve()
    }
    const timer = setTimeout(() => {
      cycleIdleWaiters = cycleIdleWaiters.filter((w) => w !== waiter)
      reject(new Error(timeoutError))
    }, convergenceTimeoutMs)
    cycleIdleWaiters.push(waiter)
  })
}

/* --------------------------- status announcements --------------------------- */

/** Rejection/restore announcement text (fed to `#mdpreview-status`, role=status). */
export const EDIT_OUTCOME_REJECTED_TEXT =
  'Edit could not be applied. The block was restored.'

/** `__testing` seam: the Node tests inject a fake status node (no DOM). */
let statusNodeOverride: { textContent: string | null } | null = null

function statusNode(): { textContent: string | null } | null {
  if (statusNodeOverride) return statusNodeOverride
  if (typeof document === 'undefined') return null
  return document.getElementById('mdpreview-status')
}

/** Write the `role="status"` live region OUTSIDE #mdpreview-root (pane remounts
 *  and patches can never destroy it mid-announcement). */
function announceStatus(text: string): void {
  const node = statusNode()
  if (node) node.textContent = text
}

/**
 * Size-cap refusal announcement: block editing is unavailable for this document.
 * Deliberately does NOT promise that Source is editable: the native raw editor
 * has its own, larger cap above which it opens read-only, and that cap is not
 * part of the render request, so the viewer cannot know which case applies.
 */
export const EDIT_SIZE_CAP_TEXT =
  'This document is too large to edit blocks in place. Switch to Source to work with the text.'

/**
 * The begin-edit gate shared by every open path (click, queued click, host
 * `beginBlockEdit`). A size-cap refusal is a persistent document property, not
 * a transient race, so it is announced on the status channel instead of only
 * being logged. The same applies to incompatible line endings.
 */
function beginEditGate(): string | null {
  const refusal = beginEditRefusalForCycle(
    state.view,
    state.capabilities,
    state.activeEdit,
    utf8ByteLength(state.markdown),
    state.cycle,
  )
  if (refusal === REFUSAL_SIZE_CAP) announceStatus(EDIT_SIZE_CAP_TEXT)
  // markdown-it counts a lone CR as a line break. The native buffer and
  // sliceBlock count only LF/CRLF, so even a later block could replace the
  // wrong lines. Keep Source available without rewriting the original file.
  if (!refusal && /\r(?!\n)/.test(state.markdown)) {
    const message = 'This document uses lone carriage returns. Switch to Source to edit it.'
    announceStatus(message)
    return message
  }
  return refusal
}

/* --------------------------- scroll/focus plumbing -------------------------- */

/** Correlation/staleness keys stamped onto a commit — from the last validated render. */
function commitContext(): EditCommitContext {
  return {
    renderToken: state.lastRequest?.renderToken ?? '',
    documentRevision: state.documentRevision,
  }
}

/**
 * Fallback-path scroll preservation (N4-web): captured at the START of every
 * apply cycle — commits AND external pushes (undo/redo/revert), so a full
 * remount never jumps to the top. The patch path skips the restore (anchor
 * correction inside {@link patchContent} replaces it) and drops the capture.
 */
let pendingScrollTop: number | null = null
/**
 * A11y focus preservation (M3): a commit REMOUNT replaces the pane wholesale,
 * which would drop keyboard focus to <body> — the remount focuses
 * `#mdpreview-root` instead. The patch path targets the patched-in replacement
 * block instead (A1) and clears this.
 */
let pendingFocusRoot = false

function captureScrollTop(): void {
  if (typeof document === 'undefined') return
  pendingScrollTop = document.scrollingElement?.scrollTop ?? null
}

/** Restore the pre-apply scrollTop after a full remount (fallback path only). */
function restoreScrollTop(): void {
  if (pendingScrollTop === null) return
  const el = document.scrollingElement
  if (el) el.scrollTop = pendingScrollTop
  pendingScrollTop = null
}

/**
 * After a commit re-render REMOUNTS the pane, move keyboard focus to the root
 * (tabindex="-1" in preview.html) so it never silently drops to <body> (M3 a11y).
 * `preventScroll` keeps the scroll restore above authoritative.
 */
function restorePendingFocus(root: HTMLElement): void {
  if (!pendingFocusRoot) return
  pendingFocusRoot = false
  try {
    root.focus({ preventScroll: true })
  } catch {
    /* focus is best-effort — an unfocusable root must never fail the render */
  }
}

/** Duck-typed viewport top of a (possibly fake) element, or null. */
function rectTop(el: unknown): number | null {
  const probe = el as { getBoundingClientRect?: () => { top: number } }
  if (typeof probe?.getBoundingClientRect !== 'function') return null
  try {
    return probe.getBoundingClientRect().top
  } catch {
    return null
  }
}

/**
 * B4 scroll stability: WebKit has no scroll anchoring, so open/close swaps and
 * the patch re-align the scroller by the delta of a reference element's
 * viewport top (recorded BEFORE the DOM change).
 */
function correctScrollDelta(beforeTop: number | null, afterEl: unknown): void {
  if (beforeTop === null || typeof document === 'undefined') return
  const afterTop = rectTop(afterEl)
  const scroller = document.scrollingElement
  if (afterTop === null || !scroller) return
  const delta = afterTop - beforeTop
  if (delta !== 0) scroller.scrollTop += delta
}

/* ------------------------------- ghost (A2) --------------------------------- */

/**
 * Put the displaced content back where the textarea sits: the block element
 * ('swap-element') or the recorded `<li>` child list ('swap-children'), then
 * return focus to the restore target and REMOVE its transient tabindex (P0.4 —
 * the stamp must never outlive the edit). Shared by the cancel path and the
 * ghost's timeout restore. All duck-typed (Node tests use structural fakes).
 */
function restoreDisplacedContent(
  textarea: BlockEditTextareaLike,
  original: unknown,
  mode: 'swap-element' | 'swap-children' | undefined,
  focusReturn: unknown,
): void {
  const beforeTop = rectTop(textarea)
  if (mode === 'swap-children' && Array.isArray(original)) {
    textarea.replaceWith(...(original as unknown[]))
  } else {
    textarea.replaceWith(original)
  }
  const target = (focusReturn ?? original) as RestoreTargetLike
  if (typeof target.focus === 'function') target.focus({ preventScroll: true })
  if (typeof target.removeAttribute === 'function') target.removeAttribute('tabindex')
  // B4: re-align the scroller so the restored block's top stays where the
  // textarea's was (close-side half of the open/close correction).
  correctScrollDelta(beforeTop, focusReturn ?? original)
}

/**
 * Convert the (already closed) edit's textarea into the committed ghost IN
 * PLACE (A2): readOnly + aria-busy + `.mdpreview-ghost` (the CSS contract keys
 * the dimmed pending state on exactly these), arm the bounded restore. The
 * input/keydown/blur handlers stay attached but are DEAD by construction:
 * every one of them re-enters through `closeOpenBlockEdit`, which no-ops once
 * `activeEdit`/`blockEditDom` are null (gate-on-ghost-ness, per plan A2).
 */
function armGhost(dom: BlockEditSwapDom, editId: string): void {
  disposeGhost() // at most one ghost — the begin gate makes a second unreachable
  const t = dom.textarea
  if ('readOnly' in t || typeof t.setAttribute === 'function') t.readOnly = true
  t.setAttribute?.('aria-busy', 'true')
  t.classList?.add('mdpreview-ghost')
  state.ghost = {
    node: t,
    paneIndex: dom.topLevelIndex ?? 0,
    editId,
    armedAtRevision: state.documentRevision,
    restoreTimer: setTimeout(restoreGhostOnTimeout, convergenceTimeoutMs),
    original: dom.original,
    mode: dom.mode ?? 'swap-element',
    focusReturn: dom.focusReturn ?? dom.original,
  }
}

/**
 * Drop the ghost record + timer. Called from the pane-resetting paths that carry
 * ARRIVING CONTENT — the patch force-replace, mountContent, the fallback (C1) —
 * where the ghost NODE is (about to be) destroyed with the pane content, so no
 * restore is wanted. `restore: true` is for the surgical mermaid reset, which
 * does NOT replace the pane wholesale: the ghost node would otherwise linger
 * untracked (and desync the placeholder zip). The REVISION-LESS wholesale
 * repaints (setAppearance re-theme, mermaid wholesale repopulate) no longer
 * call this — they go through {@link repaintPanePreservingGhost},
 * which keeps the ghost ARMED across the repaint.
 */
function disposeGhost(restore = false): void {
  const ghost = state.ghost
  if (!ghost) return
  clearTimeout(ghost.restoreTimer)
  state.ghost = null
  if (restore) {
    restoreDisplacedContent(ghost.node, ghost.original, ghost.mode, ghost.focusReturn)
  }
}

/**
 * Wholesale `innerHTML` repaint that does NOT carry newer content
 * (setAppearance's re-theme reset, the mermaid wholesale repopulate — both paint
 * from the CACHED pre-edit `result.html`). Plan A2 locks ghost disposal to
 * arriving content newer than `armedAtRevision`; disposing here would flash the
 * PRE-edit block inside the commit→apply window — the exact artifact A2 exists
 * to remove. So the ghost record (and its bounded restore timer) stays ARMED,
 * and the ghost NODE is re-seated into the fresh pane at its `paneIndex`; the
 * pending apply's force-replace (or the timeout restore) still resolves it, and
 * `prevBlocks` is untouched by these repaints so the coordinate holds. Re-seat
 * is only provably safe for the simple shape — a 'swap-element' ghost sitting
 * DIRECTLY at its top-level paneIndex (a 'swap-children' textarea lives INSIDE
 * its `<li>` (P0.1): hoisting it to top level would break list semantics; a
 * nested swap-element likewise) — verified BEFORE the repaint against the live
 * pane. Anything else falls back to disposal with a warn log (documented
 * choice: the flash survives only in the nested shapes, never the common one).
 */
function repaintPanePreservingGhost(pane: HTMLElement, html: string): void {
  const ghost = state.ghost
  const reseat =
    ghost !== null &&
    ghost.mode === 'swap-element' &&
    pane.children.item(ghost.paneIndex) === (ghost.node as unknown as Element)
  pane.innerHTML = html
  if (!ghost) return
  const block = reseat ? pane.children.item(ghost.paneIndex) : null
  if (block) {
    block.replaceWith(ghost.node as unknown as Element)
    return
  }
  state.host.log(
    'warn',
    'ghost re-seat failed after a revision-less pane repaint — disposing (pre-edit block shown until the apply lands)',
  )
  const { editId, armedAtRevision } = ghost
  disposeGhost() // node already died with the repaint — record + timer must go too
  armOrphanedCommitWatchdog(editId, armedAtRevision)
}

/**
 * The re-seat fallback above disposes the ghost
 * record — its node died with the repaint — which also clears the bounded
 * restore net. The DOM half of that net is moot here (the repaint already shows
 * the pre-edit block, exactly what the timeout restore would produce), but a
 * genuinely wedged apply — the precise case the net guards — would then time out
 * SILENTLY: no `role="status"` announcement, a queued open stranded, the cycle
 * idled only by its own timer. This detached watchdog keeps the user-facing half:
 * if no newer content arrived by the shared convergence bound, announce + log +
 * drop the queue + force the cycle idle. Everything it does is idempotent, so a
 * watchdog firing after normal reconvergence no-ops on the revision check (the
 * apply that reconverges always carries `documentRevision > armedAtRevision` —
 * the same A2 gate the ghost force-replace rides).
 */
function armOrphanedCommitWatchdog(editId: string, armedAtRevision: number): void {
  setTimeout(() => {
    if (state.documentRevision > armedAtRevision) return // reconverged — no-op
    announceStatus(EDIT_OUTCOME_REJECTED_TEXT)
    state.host.log(
      'warn',
      `orphaned-commit watchdog: edit ${editId} (revision ${armedAtRevision}) never reconverged after a ghost re-seat fallback`,
    )
    dropQueuedOpen('the pending edit timed out')
    completeCycleNow('orphaned-commit watchdog')
  }, convergenceTimeoutMs)
}

/**
 * The ghost's bounded restore (A2): the apply never arrived (host rejected
 * before pushing is IMPOSSIBLE — every verdict re-pushes — so this covers the
 * genuinely wedged cases: viewer request-build error, host not ready/nil doc,
 * callAsyncJavaScript failure, window closed). Restore the original content,
 * announce + log, drop any queued open, and force the cycle idle so editing
 * un-wedges.
 */
function restoreGhostOnTimeout(): void {
  const ghost = state.ghost
  if (!ghost) return
  state.ghost = null
  restoreDisplacedContent(ghost.node, ghost.original, ghost.mode, ghost.focusReturn)
  announceStatus(EDIT_OUTCOME_REJECTED_TEXT)
  state.host.log(
    'warn',
    `ghost timeout: edit ${ghost.editId} (revision ${ghost.armedAtRevision}) never reconverged — original block restored`,
  )
  dropQueuedOpen('the pending edit timed out')
  completeCycleNow('ghost timeout')
}

/* ------------------------------- queue (A3) --------------------------------- */

/**
 * Should a mousedown ARM the queued click-through? Pure (exported for the Node
 * race-table tests): only while the direct open would be refused for a
 * TRANSIENT reason — cycle busy, a mutable edit open elsewhere, or a ghost
 * pending — and never during an export capture (A3: refuse queueing while the
 * pane is being serialized) or outside editing+rendered.
 */
export function shouldArmQueuedOpen(args: {
  view: ViewState
  cycle: EditCycle
  activeEditOpen: boolean
  ghostPending: boolean
  exportInFlight: boolean
}): boolean {
  if (args.exportInFlight) return false
  if (args.view.interaction !== 'editing' || args.view.surface !== 'rendered') return false
  return !cycleIsIdle(args.cycle) || args.activeEditOpen || args.ghostPending
}

/**
 * The revision the queued open must see applied before it may fire (A3). Pure,
 * exported for the tests. While APPLYING, the in-flight apply itself counts
 * (its content is what the click will land on); while COMMITTING, the commit's
 * round-trip must land (sinceRevision + 1); while idle-with-open-edit, the
 * edit's future commit must land (current revision + 1 — the clean-cancel path
 * bypasses this gate entirely).
 */
export function queuedOpenExpectedRevision(cycle: EditCycle, documentRevision: number): number {
  if (cycle.phase === 'applying') return cycle.sinceRevision ?? documentRevision
  if (cycle.phase === 'committing') return cycle.sinceRevision + 1
  return documentRevision + 1
}

/**
 * Why a queued open must be DROPPED at fire time, or null to open (A3 race
 * rules, locked). Pure — the DOM-derived facts arrive as booleans; exported so
 * the race table is one assertion per row.
 */
export function queuedOpenDropReason(args: {
  applySucceeded: boolean
  appliedRevision: number | null
  expectedRevisionAtLeast: number
  elementConnected: boolean
  elementInPane: boolean
  viewEditingRendered: boolean
  exportInFlight: boolean
}): string | null {
  if (!args.applySucceeded) return 'the document apply failed'
  if (args.appliedRevision === null || args.appliedRevision < args.expectedRevisionAtLeast) {
    // Rejected/stale: the buffer never advanced to what the click was promised.
    return 'the edit was rejected (revision gate)'
  }
  if (args.exportInFlight) return 'an export capture is in flight'
  if (!args.viewEditingRendered) return 'the view left editing+rendered'
  if (!args.elementConnected || !args.elementInPane) {
    return 'the queued block no longer exists'
  }
  return null
}

function dropQueuedOpen(reason: string): void {
  if (!state.queuedOpen) return
  state.queuedOpen = null
  state.host.log('debug', `queued block open dropped: ${reason}`)
}

/**
 * Fire the queued open on a MICROTASK (never synchronously from the completion
 * path — the begin gate must observe the fully settled post-apply state). The
 * identity check tolerates a replacement (depth 1) or drop in between.
 */
function fireQueuedOpen(queued: QueuedBlockOpen): void {
  queueMicrotask(() => {
    if (state.queuedOpen !== queued) return // replaced or dropped meanwhile
    state.queuedOpen = null
    if (!cycleIsIdle(state.cycle) || state.activeEdit !== null || exportInFlight) return
    if (state.view.interaction !== 'editing' || state.view.surface !== 'rendered') return
    if (!queued.element.isConnected || !state.previewEl?.contains(queued.element)) return
    // Re-read the LIVE re-stamped attrs (the patch keep-ops restamped them) —
    // never the line range from click time (it may have shifted).
    const block = queued.element.closest('[data-source-start][data-source-end]')
    if (!block) return
    const range = parseBlockRange(
      block.getAttribute('data-source-start'),
      block.getAttribute('data-source-end'),
    )
    if (!range) return
    const target = resolveEditDomTarget(block)
    if (!target) return
    const refusal = beginBlockEditForElement(target, range, 'mouse', {
      clientX: queued.clientX,
      clientY: queued.clientY,
    })
    if (refusal) state.host.log('debug', `queued block open refused: ${refusal}`)
  })
}

/**
 * The `applying → idle` edge's queue drain (A3): fires the queued open when the
 * apply SUCCEEDED at (at least) the promised revision, else drops it with the
 * race-table reason. `appliedRevision === null` means the render failed.
 */
function drainQueuedOpen(appliedRevision: number | null): void {
  const queued = state.queuedOpen
  if (!queued) return
  const reason = queuedOpenDropReason({
    applySucceeded: appliedRevision !== null,
    appliedRevision,
    expectedRevisionAtLeast: queued.expectedRevisionAtLeast,
    elementConnected: queued.element.isConnected === true,
    elementInPane: state.previewEl?.contains(queued.element) === true,
    viewEditingRendered:
      state.view.interaction === 'editing' && state.view.surface === 'rendered',
    exportInFlight,
  })
  if (reason !== null) {
    dropQueuedOpen(reason)
    if (reason === 'the edit was rejected (revision gate)') {
      announceStatus(EDIT_OUTCOME_REJECTED_TEXT)
    }
    return
  }
  fireQueuedOpen(queued)
}

/**
 * Queued-open remap, run right after the patch ops: a queued element inside a
 * REPLACED top-level block is relocated via the indexMap ONLY when it WAS
 * itself a top-level child; a nested queued element has no stable identity
 * across a replace and is dropped (at fire time, via the isConnected gate).
 */
function remapQueuedOpenAfterPatch(indexMap: Map<number, number>, previewEl: HTMLElement): void {
  const queued = state.queuedOpen
  if (!queued || queued.element.isConnected) return
  if (!queued.wasTopLevel) return // nested-and-replaced → drop (fire-time gate)
  const nextIndex = indexMap.get(queued.prevTopLevelIndex)
  if (nextIndex === undefined) return // removed → drop (fire-time gate)
  const replacement = previewEl.children.item(nextIndex)
  if (replacement) queued.element = replacement
}

/* ------------------------------- a11y (M3) --------------------------------- */

/**
 * The root's `aria-live` politeness for the CURRENT viewer state (M3:
 * a blanket `aria-live="polite"` announces EVERY re-render). Pure decision helper:
 * announcements are suppressed while the editing interaction is active (every
 * block-edit commit re-renders the pane) or while the edit cycle is busy — P0.2:
 * `cycleBusy = cycle.phase !== 'idle'`, which now also covers the committing
 * window BEFORE the host push arrives (the old boolean latch missed it); the
 * patch path inherits this unchanged (a patched apply announces nothing).
 * Reading-mode renders stay politely announced. Exported for the Node tests.
 */
export function ariaLiveValue(interaction: Interaction, cycleBusy: boolean): 'off' | 'polite' {
  return interaction === 'editing' || cycleBusy ? 'off' : 'polite'
}

/** Re-stamp `#mdpreview-root`'s aria-live from the live viewer state. DOM-guarded
 * (Node tests exercise the callers without a document). */
function updateRootAriaLive(): void {
  if (typeof document === 'undefined') return
  const root = document.getElementById('mdpreview-root')
  if (root) {
    root.setAttribute('aria-live', ariaLiveValue(state.view.interaction, !cycleIsIdle(state.cycle)))
  }
}

/**
 * Structural view of an element for {@link deriveHeadingContext} — exactly the
 * three members the walk reads, so the Node tests can probe it without a DOM
 * (a real `Element` satisfies it structurally).
 */
export interface BlockContextProbe {
  tagName: string
  textContent: string | null
  previousElementSibling: BlockContextProbe | null
}

const HEADING_TAG_RE = /^h[1-6]$/i
const HEADING_CONTEXT_MAX = 80

/**
 * Cheap heading context for the edit textarea's accessible name: the block itself
 * when it IS a heading, else the nearest PRECEDING top-level sibling heading
 * (blocks are top-level siblings under the preview pane, so this is a short
 * sibling walk — never a layout pass). Whitespace-collapsed and capped at
 * {@link HEADING_CONTEXT_MAX} chars; null when nothing usable exists.
 */
export function deriveHeadingContext(block: BlockContextProbe | null): string | null {
  for (let el = block; el !== null; el = el.previousElementSibling) {
    if (!HEADING_TAG_RE.test(el.tagName)) continue
    const text = (el.textContent ?? '').replace(/\s+/g, ' ').trim()
    if (text.length === 0) return null
    return text.length > HEADING_CONTEXT_MAX
      ? `${text.slice(0, HEADING_CONTEXT_MAX - 1)}…`
      : text
  }
  return null
}

/** The block-edit textarea's `aria-label`, with optional heading context. Pure. */
export function blockEditAriaLabel(headingContext: string | null): string {
  return headingContext === null
    ? 'Edit Markdown block'
    : `Edit Markdown block — ${headingContext}`
}

/**
 * Close the open block edit (no-op when none is open). `requested === 'cancel'`
 * (Escape — UNCHANGED semantics: the only abandon path) restores the
 * displaced content and posts `editBlockCancelled`; `requested === 'commit'`
 * (blur / Cmd+Enter / settle) resolves through {@link settleDecision}, so an
 * unchanged text takes the cancel path and never dirties the document
 * (isNoopCommit). A DIRTY commit does NOT restore (A2): the textarea converts
 * in place into the committed ghost and the apply cycle's force-replace (or the
 * ghost's bounded restore) reconverges the pane — no flash, nothing repaints
 * until the real content arrives. All decisions are the pure helpers'; this is
 * only the DOM/post glue. Returns true iff an editApplied commit was POSTED to
 * the host (the export path waits for that commit's apply cycle).
 */
function closeOpenBlockEdit(requested: 'commit' | 'cancel'): boolean {
  const active = state.activeEdit
  const dom = blockEditDom
  if (!active || !dom || blockEditClosing) return false
  blockEditClosing = true
  // IME (B5): a host-driven settle can land mid-composition — force the
  // composition closed (blur commits the IME buffer into `.value`) BEFORE
  // reading the text, then proceed synchronously. The deferred blur-commit
  // latch cannot double-commit: its compositionend re-entry goes through this
  // function again and no-ops once activeEdit is null (closing-latch pattern).
  if (blockEditComposing && typeof dom.textarea.blur === 'function') {
    dom.textarea.blur()
  }
  const text = dom.textarea.value
  const action = requested === 'cancel' ? 'cancel' : settleDecision(active, text)
  if (action === 'commit') {
    // A2 committed ghost: clear the MUTABLE edit FIRST (the settle invariant is
    // about mutable edits — settleOpenBlockEdit must see none from here on),
    // then convert the textarea in place. NO restore: restoring would paint the
    // stale block for one frame before the apply repaints it (the exact flash
    // A2 exists to remove).
    state.activeEdit = null
    blockEditDom = null
    blockEditClosing = false
    resetImeState()
    const transition = editCommit(active, commitContext(), text)
    // P0.2: `idle → committing` BEFORE the notifyEditApplied post —
    // the begin gate must already refuse new edits while the post is in flight
    // (the exact gap Bug #1's silent drop lived in). An illegal step (cycle not
    // idle — should be unreachable past the begin gate) is logged by stepCycle
    // and the commit still posts: the host's revision validator is the
    // authoritative staleness arbiter, never this machine.
    stepCycle(beginCommit(state.cycle, active.editId, state.documentRevision), 'beginCommit')
    armGhost(dom, active.editId)
    // Full-remount fallback focus (M3): the PATCH path retargets focus to the
    // patched-in replacement block and clears this (A1).
    pendingFocusRoot = true
    if (transition.message) {
      state.host.notifyEditApplied(transition.message)
      return true
    }
    return false
  }
  // Cancel path (Escape / clean settle): restore immediately — this IS the
  // outcome. Replacing the focused textarea fires its blur; the closing latch
  // above guards the re-entry. Focus + tabindex removal live in the restore
  // helper (P0.4).
  restoreDisplacedContent(dom.textarea, dom.original, dom.mode, dom.focusReturn)
  state.activeEdit = null
  blockEditDom = null
  blockEditClosing = false
  resetImeState()
  state.host.notifyEditBlockCancelled()
  // A3: a CLEAN settle of A triggered by clicking B opens B immediately on a
  // microtask — no apply will ever arrive to drain the queue.
  const queued = state.queuedOpen
  if (queued && cycleIsIdle(state.cycle)) fireQueuedOpen(queued)
  return false
}

/** Reset the IME latches whenever the edit's textarea leaves mutable service. */
function resetImeState(): void {
  blockEditComposing = false
  blockEditPendingBlurCommit = false
}

/**
 * Commit-or-cancel any open block edit BEFORE pane DOM is reset/re-injected — an
 * innerHTML reset would silently destroy an open edit textarea (locked decision:
 * commit-or-cancel before ANY re-render). Semantics: commit-if-dirty-else-cancel
 * ({@link settleDecision}); an open edit never crosses a re-render boundary.
 * Exported (and counted for `__testing`) so every resetting path is provably wired
 * through it. Returns true iff the settle POSTED a dirty commit (C4 fix 2: the
 * export capture must then wait for the resulting apply cycle to complete).
 */
export function settleOpenBlockEdit(): boolean {
  settleOpenBlockEditCalls += 1
  return closeOpenBlockEdit('commit')
}

/* --------------------------- edit target (P0.1) ----------------------------- */

/**
 * Nested-target DOM model (P0.1). `closest()` now resolves the
 * INNERMOST attributed element (list items carry `data-source-*` at every
 * depth), so the addressed element and the patch/ghost coordinate space (A1
 * top-level indices) diverge — this struct carries both. A bare `<textarea>`
 * may never replace an `<li>` (invalid DOM, breaks list semantics): li edits
 * use 'swap-children' (the item stays; the textarea becomes its sole child —
 * bullet/number marker stays visible, Obsidian-like).
 */
interface EditDomTarget {
  /** What the user addressed (may be an `<li>`). */
  sourceElement: Element
  /** Nearest previewEl DIRECT CHILD containing it. */
  topLevelElement: Element
  /** Ghost paneIndex + A1 force-replace index. */
  topLevelIndex: number
  replacementMode: 'swap-element' | 'swap-children'
}

/** Resolve the addressed element into the {@link EditDomTarget} model, or null
 *  when it is not (or no longer) inside the mounted preview pane. */
function resolveEditDomTarget(sourceElement: Element): EditDomTarget | null {
  const pane = state.previewEl
  if (!pane || sourceElement === pane || !pane.contains(sourceElement)) return null
  let top: Element = sourceElement
  while (top.parentElement !== null && top.parentElement !== pane) top = top.parentElement
  if (top.parentElement !== pane) return null
  const topLevelIndex = Array.prototype.indexOf.call(pane.children, top)
  if (topLevelIndex < 0) return null
  return {
    sourceElement,
    topLevelElement: top,
    topLevelIndex,
    // Only `<li>`s are nested attributed targets (source-map.ts: level-0 tokens
    // + list_item_open at any level) — everything else IS its top-level block.
    replacementMode: sourceElement.tagName.toLowerCase() === 'li' ? 'swap-children' : 'swap-element',
  }
}

/* -------------------------- edit-key decisions (B5) ------------------------- */

export type BlockEditKeyAction = 'cancel' | 'commit' | 'indent' | 'outdent' | 'none'

/**
 * Keydown routing for the edit textarea. Pure, exported for the Node tests.
 * `composing` (IME, B5) suppresses EVERYTHING: Escape/⌘Enter/Tab belong to the
 * IME while a composition session is live. ESCAPE STAYS CANCEL (the
 * only abandon path; settle-on-Escape would mint a ghost and break the
 * editBlockCancelled edge webEditBusy tracking depends on).
 */
export function blockEditKeyAction(
  key: string,
  metaKey: boolean,
  shiftKey: boolean,
  composing: boolean,
): BlockEditKeyAction {
  if (composing) return 'none'
  if (key === 'Escape') return 'cancel'
  if (key === 'Enter' && metaKey) return 'commit'
  if (key === 'Tab') return shiftKey ? 'outdent' : 'indent'
  return 'none'
}

/** Tab (B5): replace the selection with two spaces, caret after them. Pure. */
export function indentEdit(
  value: string,
  selStart: number,
  selEnd: number,
): { value: string; caret: number } {
  const clamp = (n: number): number =>
    Number.isFinite(n) ? Math.max(0, Math.min(Math.floor(n), value.length)) : 0
  const start = clamp(Math.min(selStart, selEnd))
  const end = clamp(Math.max(selStart, selEnd))
  return { value: `${value.slice(0, start)}  ${value.slice(end)}`, caret: start + 2 }
}

/** Shift+Tab (B5): remove the current line's leading two spaces, or null when
 *  the line is not indented (the event is still swallowed — preventDefault). Pure. */
export function outdentEdit(value: string, selStart: number): { value: string; caret: number } | null {
  const start = Number.isFinite(selStart)
    ? Math.max(0, Math.min(Math.floor(selStart), value.length))
    : 0
  const lineStart = start === 0 ? 0 : value.lastIndexOf('\n', start - 1) + 1
  if (value.slice(lineStart, lineStart + 2) !== '  ') return null
  return {
    value: value.slice(0, lineStart) + value.slice(lineStart + 2),
    caret: Math.max(lineStart, start - 2),
  }
}

/** B5: spellcheck ON for prose, OFF when the addressed element is a fence (<pre>). Pure. */
export function blockEditSpellcheck(sourceTagName: string): boolean {
  return sourceTagName.toLowerCase() !== 'pre'
}

/**
 * B5 link split, pure: in editing+rendered a PLAIN click on a link inside a
 * source-mapped block opens the EDIT (with caret mapping); ⌘-click — and every
 * link outside editable content (Properties panel) or outside editing+rendered —
 * stays with link interception ('follow'; the scheme allowlist still applies).
 */
export type LinkClickAction = 'edit' | 'follow'
export function linkClickAction(
  view: ViewState,
  metaKey: boolean,
  insideSourceMappedBlock: boolean,
): LinkClickAction {
  return view.interaction === 'editing' &&
    view.surface === 'rendered' &&
    insideSourceMappedBlock &&
    !metaKey
    ? 'edit'
    : 'follow'
}

/* --------------------------- caret-at-click (B3) ---------------------------- */

/**
 * Structural node view for the visible-text walk — the members a real DOM
 * `Node`/`Element` already satisfies, optional so Text nodes (no tagName /
 * getAttribute) and the Node tests' structural probes fit. The walk is manual
 * recursion (never TreeWalker) precisely so it runs on these probes.
 */
export interface CaretWalkNode {
  nodeType: number
  firstChild?: CaretWalkNode | null
  nextSibling?: CaretWalkNode | null
  tagName?: string
  nodeValue?: string | null
  getAttribute?(name: string): string | null
}

/** What the visible walk resolves a click point to (caretmap's model): the
 *  line-ish ordinal within the block + the caret offset within that line. */
export interface VisibleCaretContext {
  lineOrdinal: number
  visibleLine: string
  visibleOffset: number
}

/** Line-ish boundaries (plan B3): li/td/p/h1–h6 elements + `<br>` runs. `th`
 *  rides along with `td` (same row-cell shape). */
const LINEISH_TAG_RE = /^(?:li|p|h[1-6]|td|th)$/i

function walkSubtreeContains(root: CaretWalkNode, target: CaretWalkNode): boolean {
  if (root === target) return true
  for (let child = root.firstChild ?? null; child; child = child.nextSibling ?? null) {
    if (walkSubtreeContains(child, target)) return true
  }
  return false
}

/**
 * B3 glue, step 2 (pure over structural nodes; exported for the fallback-ladder
 * tests): resolve a caret DOM position (from caretRangeFromPoint, probed BEFORE
 * the swap) into a {@link VisibleCaretContext}. The walk counts VISIBLE text
 * only: opaque atoms ({@link isOpaqueAtom} — KaTeX/Mermaid/svg/img/code/
 * wikilink/tag/aria-hidden) consume their span and are skipped — a caret inside
 * one resolves to the atom's start, never a guess inside it. markdown-it's
 * formatting whitespace (newline-bearing whitespace-only text nodes) is not
 * rendered text and is skipped too. Returns null when the caret node is not in
 * the block (next ladder rung decides the fallback).
 */
export function computeVisibleCaretContext(
  block: CaretWalkNode,
  caretNode: CaretWalkNode | null,
  caretOffset: number,
): VisibleCaretContext | null {
  if (!caretNode) return null
  const lines: string[] = ['']
  let cur = 0
  let found: { ordinal: number; offset: number } | null = null

  const startLine = (force: boolean): void => {
    // Entering a line-ish element only breaks when the current line has content
    // (the first li/p of a block continues line 0); <br> always breaks.
    if (force || lines[cur].length > 0) {
      lines.push('')
      cur += 1
    }
  }

  const visit = (node: CaretWalkNode): void => {
    if (node.nodeType === 3 /* TEXT_NODE */) {
      const text = node.nodeValue ?? ''
      if (/^\s*$/.test(text) && text.includes('\n')) {
        // Inter-element formatting whitespace — never rendered as line text.
        if (!found && node === caretNode) found = { ordinal: cur, offset: lines[cur].length }
        return
      }
      if (!found && node === caretNode) {
        const off = Number.isFinite(caretOffset)
          ? Math.max(0, Math.min(Math.floor(caretOffset), text.length))
          : 0
        found = { ordinal: cur, offset: lines[cur].length + off }
      }
      lines[cur] += text
      return
    }
    if (node.nodeType !== 1 /* ELEMENT_NODE */) return
    const tag = node.tagName ?? ''
    if (node !== block && isOpaqueAtom(tag, node.getAttribute?.('class') ?? '', node.getAttribute?.('aria-hidden') ?? null)) {
      if (!found && walkSubtreeContains(node, caretNode)) {
        found = { ordinal: cur, offset: lines[cur].length }
      }
      return
    }
    if (tag.toLowerCase() === 'br') {
      if (!found && node === caretNode) found = { ordinal: cur, offset: lines[cur].length }
      startLine(true)
      return
    }
    if (node !== block && LINEISH_TAG_RE.test(tag)) startLine(false)
    // Element-anchored caret positions address a CHILD INDEX (caretRangeFromPoint
    // may return the element itself) — resolved to the visible offset before the
    // indexed child.
    let childIndex = 0
    for (let child = node.firstChild ?? null; child; child = child.nextSibling ?? null) {
      if (!found && node === caretNode && childIndex === Math.floor(caretOffset)) {
        found = { ordinal: cur, offset: lines[cur].length }
      }
      visit(child)
      childIndex += 1
    }
    if (!found && node === caretNode) found = { ordinal: cur, offset: lines[cur].length }
  }

  visit(block)
  if (!found) return null
  const hit: { ordinal: number; offset: number } = found
  return { lineOrdinal: hit.ordinal, visibleLine: lines[hit.ordinal], visibleOffset: hit.offset }
}

/**
 * B3 glue, step 3 (pure; exported for the tests): visible context → textarea
 * seed offset, via caretmap's ladder — ordinal → seed line → within-line LCS.
 * Lines beyond {@link ALIGN_MAX_CHARS} prefer the LINE-START fallback (the
 * capped LCS would truncate anyway; line start is the honest answer). Always
 * in `[0, seed.length]`.
 */
export function mapVisibleCaretToSeedOffset(seed: string, ctx: VisibleCaretContext): number {
  const seedLines = seed.split('\n')
  const lineIndex = resolveSourceLineByOrdinal(seedLines, ctx.lineOrdinal)
  const lineStart = lineStartOffset(seed, lineIndex)
  const sourceLine = (seedLines[lineIndex] ?? '').replace(/\r$/, '')
  if (ctx.visibleLine.length > ALIGN_MAX_CHARS || sourceLine.length > ALIGN_MAX_CHARS) {
    return caretFallback(seed, lineStart)
  }
  const within = alignWithinLine(ctx.visibleLine, sourceLine, ctx.visibleOffset)
  return Math.min(lineStart + within, seed.length)
}

/** Feature-detected caret-from-point probe (WebKit ships caretRangeFromPoint;
 *  the standard caretPositionFromPoint is the forward-compat arm). */
function caretPointProbe(x: number, y: number): { node: Node; offset: number } | null {
  const doc = document as Document & {
    caretRangeFromPoint?(x: number, y: number): Range | null
    caretPositionFromPoint?(x: number, y: number): { offsetNode: Node; offset: number } | null
  }
  try {
    if (typeof doc.caretRangeFromPoint === 'function') {
      const range = doc.caretRangeFromPoint(x, y)
      if (range) return { node: range.startContainer, offset: range.startOffset }
    } else if (typeof doc.caretPositionFromPoint === 'function') {
      const pos = doc.caretPositionFromPoint(x, y)
      if (pos) return { node: pos.offsetNode, offset: pos.offset }
    }
  } catch {
    /* probe failure is a ladder rung, never an error */
  }
  return null
}

/**
 * The full B3 ladder for a click open. MAPPING FAILURE NEVER BLOCKS OPENING:
 * every rung degrades — probe miss / outside-block / walk miss → end-of-seed
 * ({@link caretFallback}); the pure steps themselves degrade line-start-ward.
 */
function resolveCaretOffsetForClick(
  sourceElement: Element,
  clientX: number,
  clientY: number,
  seed: string,
): number {
  try {
    const probe = caretPointProbe(clientX, clientY)
    if (probe && (probe.node === sourceElement || sourceElement.contains(probe.node))) {
      const ctx = computeVisibleCaretContext(
        sourceElement as unknown as CaretWalkNode,
        probe.node as unknown as CaretWalkNode,
        probe.offset,
      )
      if (ctx) return mapVisibleCaretToSeedOffset(seed, ctx)
    }
  } catch {
    /* fall through to the terminal rung */
  }
  return caretFallback(seed, null)
}

/* ------------------------------ edit open (B1) ------------------------------ */

/** B1: the computed typography the textarea copies from the REPLACED element so
 *  headings edit big and fences stay mono (inline copies win over the generic
 *  `.mdpreview-block-editor` CSS `inherit`s — the CSS file says so). */
const BLOCK_TYPOGRAPHY_PROPS = [
  'font-family',
  'font-size',
  'font-weight',
  'line-height',
  'letter-spacing',
  'text-align',
  'tab-size',
  'overflow-wrap',
] as const

/** B1 box model: swap-element mirrors the replaced block's computed MARGINS
 *  (the CSS base rule pins margin:0); swap-children keeps 0 — the `<li>`
 *  provides the geometry. */
const BLOCK_MARGIN_PROPS = ['margin-top', 'margin-right', 'margin-bottom', 'margin-left'] as const

function copyComputedTypography(target: EditDomTarget, textarea: HTMLTextAreaElement): void {
  if (typeof getComputedStyle !== 'function') return
  const computed = getComputedStyle(target.sourceElement)
  for (const prop of BLOCK_TYPOGRAPHY_PROPS) {
    textarea.style.setProperty(prop, computed.getPropertyValue(prop))
  }
  if (target.replacementMode === 'swap-element') {
    for (const prop of BLOCK_MARGIN_PROPS) {
      textarea.style.setProperty(prop, computed.getPropertyValue(prop))
    }
  }
}

/**
 * Swap the edit target for the textarea seeded from the markdown cache and open
 * the edit. Returns the refusal reason (pure gate: cycle-first — P0.2 — then
 * view/capability/single-edit/size-cap), or null on success. DOM glue only —
 * every decision lives in blockedit.ts / editcycle.ts; caret math in caretmap.ts.
 */
function beginBlockEditForElement(
  target: EditDomTarget,
  range: BlockRange,
  entry: 'mouse' | 'keyboard',
  point?: { clientX: number; clientY: number },
): string | null {
  const refusal = beginEditGate()
  if (refusal) return refusal

  // Seed from the read-only markdown cache via .value — document text NEVER
  // round-trips through innerHTML (locked acceptance criterion).
  // Match textarea.value's LF normalization for both caret offsets and the
  // no-op comparison. Keep the document itself byte-faithful.
  const seed = sliceBlock(state.markdown, range.start, range.end).replace(/\r\n/g, '\n')
  // B3: probe the caret BEFORE the swap (the click point addresses pre-swap DOM);
  // keyboard entry (host beginBlockEdit) has no point → end-of-seed fallback.
  const caretOffset = point
    ? resolveCaretOffsetForClick(target.sourceElement, point.clientX, point.clientY, seed)
    : caretFallback(seed, null)

  const textarea = document.createElement('textarea')
  textarea.className = 'mdpreview-block-editor'
  textarea.value = seed
  textarea.rows = textareaRowCount(seed)
  textarea.spellcheck = blockEditSpellcheck(target.sourceElement.tagName)
  // A11y (M3): name the editor (+ the nearest heading context when cheap to find)
  // and document the commit shortcut. F3: the heading walk starts at the TOP-LEVEL
  // element — an <li>'s previousElementSibling walk can never reach a heading.
  textarea.setAttribute('aria-label', blockEditAriaLabel(deriveHeadingContext(target.topLevelElement)))
  textarea.setAttribute('aria-keyshortcuts', 'Meta+Enter')
  // B1: entry-modality stamp — the CSS shows the system-accent focus ring ONLY
  // for keyboard entry; mouse entry gets none (the Obsidian illusion).
  textarea.setAttribute('data-entry', entry)
  // B1: typographic identity — chrome comes from the CSS class; the inline
  // copies below are per-block computed values (they win by design).
  copyComputedTypography(target, textarea)

  // B1/M8 autosize: `field-sizing: content` when the engine has it, else the JS
  // path IS the shipping path — ONE scrollHeight read per input, height written
  // only on change, never `height:'auto'` first (that forces a second layout).
  const supportsFieldSizing =
    typeof CSS !== 'undefined' &&
    typeof CSS.supports === 'function' &&
    CSS.supports('field-sizing', 'content')
  let autosizeHeight = -1
  const autosize = (): void => {
    if (supportsFieldSizing) return
    const height = textarea.scrollHeight
    if (height !== autosizeHeight) {
      autosizeHeight = height
      textarea.style.height = `${height}px`
    }
  }
  if (supportsFieldSizing) {
    textarea.style.setProperty('field-sizing', 'content')
  } else {
    textarea.addEventListener('input', autosize)
  }

  // IME (B5): track the composition session; a blur mid-composition defers the
  // commit to compositionend (the IME's own commit fires blur in some layouts).
  textarea.addEventListener('compositionstart', () => {
    blockEditComposing = true
  })
  textarea.addEventListener('compositionend', () => {
    blockEditComposing = false
    if (blockEditPendingBlurCommit) {
      blockEditPendingBlurCommit = false
      closeOpenBlockEdit('commit')
    }
  })
  textarea.addEventListener('keydown', (ev: KeyboardEvent) => {
    const action = blockEditKeyAction(
      ev.key,
      ev.metaKey,
      ev.shiftKey,
      ev.isComposing || blockEditComposing,
    )
    if (action === 'none') return
    // Handled here means handled ONLY here: stop propagation so Escape can never
    // also dismiss anything up the tree (host chrome, a future overlay) (M3).
    ev.preventDefault()
    ev.stopPropagation()
    if (action === 'cancel') {
      closeOpenBlockEdit('cancel')
    } else if (action === 'commit') {
      closeOpenBlockEdit('commit')
    } else if (action === 'indent') {
      const next = indentEdit(textarea.value, textarea.selectionStart, textarea.selectionEnd)
      textarea.value = next.value
      textarea.setSelectionRange(next.caret, next.caret)
      autosize()
    } else {
      const next = outdentEdit(textarea.value, textarea.selectionStart)
      if (next) {
        textarea.value = next.value
        textarea.setSelectionRange(next.caret, next.caret)
        autosize()
      }
    }
  })
  textarea.addEventListener('blur', () => {
    if (blockEditComposing) {
      blockEditPendingBlurCommit = true // deferred to compositionend (B5)
      return
    }
    closeOpenBlockEdit('commit')
  })

  // The restore target returns to (or stays in) the tree and receives focus back
  // on close — stamp programmatic focusability BEFORE the swap; REMOVED on
  // close/restore (P0.4: the stamp must never leak into exports or linger).
  target.sourceElement.setAttribute('tabindex', '-1')
  // B4: record the replaced content's viewport top BEFORE the swap.
  const beforeTop = rectTop(target.sourceElement)

  let original: unknown
  if (target.replacementMode === 'swap-children') {
    // P0.1: the <li> stays in the tree (marker stays visible); its children are
    // recorded for the cancel/timeout restore and the textarea becomes its sole child.
    original = Array.from(target.sourceElement.childNodes)
    target.sourceElement.replaceChildren(textarea)
  } else {
    original = target.sourceElement
    target.sourceElement.replaceWith(textarea)
  }

  state.activeEdit = {
    editId: makeEditId(),
    startLine: range.start,
    endLine: range.end,
    originalText: seed,
  }
  blockEditDom = {
    textarea,
    original,
    mode: target.replacementMode,
    topLevelIndex: target.topLevelIndex,
    focusReturn: target.sourceElement,
  }
  resetImeState()
  autosize()
  textarea.focus({ preventScroll: true }) // B4
  try {
    textarea.setSelectionRange(caretOffset, caretOffset)
  } catch {
    /* selection is best-effort — caret mapping never blocks the edit */
  }
  // B4: re-align the scroller so the block's top does not shift on open.
  correctScrollDelta(beforeTop, textarea)
  state.host.notifyEditBlockStarted(range.start, range.end)
  // A3 hygiene: a successful direct open supersedes anything the same gesture queued.
  state.queuedOpen = null
  return null
}

/**
 * Delegated click-to-edit + queued-intent capture: bound once on the root (like
 * link interception). `closest()` resolves the INNERMOST attributed element
 * (P0.1 stamps `data-source-*` on list items at every depth — the old "closest
 * can never land on a nested block" claim is false since v1.2). Clicks inside
 * the open editor are the edit itself; anchor handling cooperates with link
 * interception via {@link linkClickAction} (B5).
 */
function ensureBlockEditInterception(root: HTMLElement): void {
  if (blockEditInterceptionBound) return
  blockEditInterceptionBound = true
  // A3 intent capture on mousedown-CAPTURE: it must observe the pre-gesture
  // state — the textarea's blur (focus moves on mousedown's default action)
  // settles edit A before the click event, and the click gate refuses while the
  // cycle is busy. Depth 1: a newer mousedown REPLACES the queued open.
  root.addEventListener(
    'mousedown',
    (ev: MouseEvent) => {
      const target = ev.target
      if (!(target instanceof Element)) return
      if (target.closest('.mdpreview-block-editor')) return
      if (target.closest('a') && ev.metaKey) return // ⌘-click follows the link (B5)
      if (
        !shouldArmQueuedOpen({
          view: state.view,
          cycle: state.cycle,
          activeEditOpen: state.activeEdit !== null,
          ghostPending: state.ghost !== null,
          exportInFlight,
        })
      ) {
        return
      }
      const block = target.closest('[data-source-start][data-source-end]')
      if (!block || !state.previewEl || !state.previewEl.contains(block)) return
      const domTarget = resolveEditDomTarget(block)
      state.queuedOpen = {
        element: block,
        clientX: ev.clientX,
        clientY: ev.clientY,
        expectedRevisionAtLeast: queuedOpenExpectedRevision(state.cycle, state.documentRevision),
        wasTopLevel: domTarget !== null && domTarget.topLevelElement === block,
        prevTopLevelIndex: domTarget?.topLevelIndex ?? -1,
      }
    },
    true,
  )
  root.addEventListener('click', (ev: MouseEvent) => {
    const target = ev.target
    if (!(target instanceof Element)) return
    if (target.closest('.mdpreview-block-editor')) return
    // B5 link split: only a PLAIN click on a link inside a source-mapped block in
    // editing+rendered falls through to the edit path; everything else is link
    // interception's (which already preventDefault'ed and routed it).
    const anchor = target.closest('a')
    if (
      anchor &&
      linkClickAction(state.view, ev.metaKey, anchor.closest('[data-source-start]') !== null) !==
        'edit'
    ) {
      return
    }
    // A3: direct opens are refused while the cycle is busy — the mousedown
    // capture above queued the intent (beginEditRefusalForCycle backstops).
    if (!cycleIsIdle(state.cycle)) return
    // Cheap pure gate first so reading-mode clicks cost nothing.
    if (!canBeginEdit(state.view, state.capabilities, state.activeEdit)) return
    const block = target.closest('[data-source-start][data-source-end]')
    if (!block || !state.previewEl || !state.previewEl.contains(block)) return
    // B5 drag-selection guard: releasing a text selection over the block is not
    // an open intent (allowPartialContainment — any overlap counts).
    if (typeof window !== 'undefined' && typeof window.getSelection === 'function') {
      const selection = window.getSelection()
      if (
        selection &&
        !selection.isCollapsed &&
        typeof selection.containsNode === 'function' &&
        selection.containsNode(block, true)
      ) {
        return
      }
    }
    const range = parseBlockRange(
      block.getAttribute('data-source-start'),
      block.getAttribute('data-source-end'),
    )
    if (!range) return
    const domTarget = resolveEditDomTarget(block)
    if (!domTarget) return
    const refusal = beginBlockEditForElement(domTarget, range, 'mouse', {
      clientX: ev.clientX,
      clientY: ev.clientY,
    })
    if (refusal) state.host.log('debug', `block edit refused: ${refusal}`)
  })
}

/* ----------------------------- lazy script loads --------------------------- */

/** De-dupes concurrent/ repeat injections of the same script URL. */
const scriptLoads = new Map<string, Promise<void>>()

/**
 * Injects `<script src=…>` once and resolves on load (rejects on error). Subsequent
 * calls for the same URL return the cached promise, so the script is fetched/evaluated
 * exactly once. `async = false` preserves evaluation order for the awaited caller.
 */
function loadScriptOnce(src: string): Promise<void> {
  const existing = scriptLoads.get(src)
  if (existing) return existing
  const p = new Promise<void>((resolve, reject) => {
    const el = document.createElement('script')
    el.src = src
    el.async = false
    el.addEventListener('load', () => resolve(), { once: true })
    el.addEventListener('error', () => reject(new Error(`failed to load ${src}`)), { once: true })
    document.head.appendChild(el)
  })
  scriptLoads.set(src, p)
  return p
}

/** Path-A only: pull in the (heavy) renderer bundle before calling renderToHTML (R2). */
function ensureRendererLoaded(): Promise<void> {
  if (globalThis.mdpreviewRenderer) return Promise.resolve()
  return loadScriptOnce('renderer.bundle.js')
}

/** Deterministic Mermaid lazy-load: fetch the vendored UMD before injectMermaid (R3). */
function ensureMermaidScript(): Promise<void> {
  if (globalThis.mermaid) return Promise.resolve()
  return loadScriptOnce('assets/mermaid.min.js')
}

/* --------------------------------- helpers --------------------------------- */

function now(): number {
  return typeof performance !== 'undefined' && typeof performance.now === 'function'
    ? performance.now()
    : Date.now()
}

function errMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err)
}

function mermaidThemeForAppearance(a: Appearance): string {
  return a === 'dark' ? 'dark' : 'default'
}

function plainTextFallback(root: HTMLElement, text: string): void {
  root.replaceChildren()
  const pre = document.createElement('pre')
  pre.className = 'mdpreview-fallback'
  pre.textContent = text
  root.appendChild(pre)
}

/* ------------------------------ theme & appearance ------------------------- */

/**
 * The KaTeX stylesheet ships in the bundle but is NOT linked by preview.html (it is
 * dead weight for the overwhelmingly math-free common case). Pure decision helper:
 * a render needs it iff the document actually produced math. The stats count is the
 * primary signal; the class probe covers Path-B results whose stats a buggy
 * pre-renderer might zero out. Exported for the Node regression test.
 */
export function needsKatexCss(result: RenderResult): boolean {
  return result.stats.mathCount > 0 || result.html.includes('class="katex')
}

/**
 * Link/unlink `themes/katex.min.css` so the tag exists iff the current document has
 * math. Inserted BEFORE the curated theme link (and the custom-CSS <style> that
 * follows it), so theme/custom CSS still wins the cascade. Idempotent across renders.
 */
function ensureKatexCss(result: RenderResult): void {
  const needed = needsKatexCss(result)
  const existing = document.getElementById('mdpreview-katex')
  if (!needed) {
    existing?.remove()
    return
  }
  if (existing) return
  const link = document.createElement('link')
  link.id = 'mdpreview-katex'
  link.rel = 'stylesheet'
  link.href = 'themes/katex.min.css'
  const themeLink = document.getElementById('mdpreview-theme')
  if (themeLink) {
    document.head.insertBefore(link, themeLink)
  } else {
    document.head.appendChild(link)
  }
}

function applyTheme(theme: ThemeSpec): void {
  // Settle FIRST: theme application accompanies pane resets/re-injection (M2a).
  settleOpenBlockEdit()
  let link = document.getElementById('mdpreview-theme') as HTMLLinkElement | null
  if (!link) {
    link = document.createElement('link')
    link.id = 'mdpreview-theme'
    link.rel = 'stylesheet'
    document.head.appendChild(link)
  }
  const href = `themes/${theme.id}.css`
  if (link.getAttribute('href') !== href) link.setAttribute('href', href)

  // Custom CSS is injected as the LAST <style> so it always wins.
  let custom = document.getElementById('mdpreview-custom-css') as HTMLStyleElement | null
  if (!custom) {
    custom = document.createElement('style')
    custom.id = 'mdpreview-custom-css'
    document.head.appendChild(custom)
  }
  custom.textContent = theme.customCss ?? ''
}

function setAppearanceClass(a: Appearance): void {
  const el = document.documentElement
  el.classList.toggle('appearance-dark', a === 'dark')
  el.classList.toggle('appearance-light', a === 'light')
}

/* ---------------------------------- mermaid -------------------------------- */

/** A Mermaid run's identity: the render generation and theme it started against. */
interface MermaidRunScope {
  generation: number
  theme: string
}

/**
 * F5: a Mermaid run may commit `mermaidRendered` only when the generation+theme it
 * captured at start still match the viewer's current generation+theme. Otherwise a new
 * render or an appearance change replaced the placeholders / changed the theme mid-run,
 * so the produced SVGs are stale and must be discarded (and re-run). Exported pure so the
 * generation-scoping decision is unit-testable without a DOM.
 */
export function mermaidRunIsCurrent(captured: MermaidRunScope, current: MermaidRunScope): boolean {
  return captured.generation === current.generation && captured.theme === current.theme
}

/** The viewer's live render/appearance scope, snapshotted for a generation comparison. */
function currentScope(): MermaidRunScope {
  return { generation: state.generation, theme: state.mermaidTheme }
}

/** What a Mermaid run must do at the moment it is about to mutate the DOM (H3). */
export type MermaidDomAction = 'abort' | 'render' | 'repopulate'

/**
 * H3 (pure, unit-testable): decide the DOM action a Mermaid run takes immediately before it
 * would inject SVGs, given whether the run is still current and whether the live preview
 * still exposes a fresh (unrendered) `.mermaid` placeholder.
 *
 *  - stale run            → `abort`      — never inject; leave the placeholders untouched for
 *                                           the current generation's run.
 *  - current, ready       → `render`     — inject into the existing placeholders.
 *  - current, NOT ready   → `repopulate` — a superseded stale run consumed/replaced the
 *                                           placeholders → reset them from the rendered HTML
 *                                           before injecting, so the current generation is
 *                                           never stranded with nothing to render.
 *
 * Combined with the re-check + reset in {@link renderMermaidInto}, a superseded generation
 * can neither corrupt the live DOM with old-theme SVGs nor leave the current generation
 * without placeholders.
 */
export function mermaidDomAction(isCurrent: boolean, placeholdersReady: boolean): MermaidDomAction {
  if (!isCurrent) return 'abort'
  return placeholdersReady ? 'render' : 'repopulate'
}

/**
 * Does `el` still expose at least one UNRENDERED `.mermaid` placeholder? A processed diagram
 * is marked `data-processed` by Mermaid (its text replaced by an `<svg>`), so a stale,
 * already-run placeholder does NOT count — the current run must repopulate fresh ones (H3).
 */
function mermaidPlaceholdersReady(el: ParentNode): boolean {
  return el.querySelector('.mermaid:not([data-processed])') !== null
}

/**
 * The H3 repopulate reset — restore fresh `.mermaid` placeholders from the
 * rendered HTML. Settles any open block edit FIRST (O5); a pending ghost is
 * RESTORED (surgical arm) or RE-SEATED across the repaint (wholesale arm —
 * neither arm carries newer content, so plan A2's revision gate
 * forbids plain disposal) — the seam + ordering stay provable without a DOM
 * (`__testing`).
 *
 * Two forms (A1 Mermaid rework): after a PATCH the pane holds per-block state a
 * wholesale reset would destroy for nothing — the surgical form replaces ONLY
 * already-processed `.mermaid` nodes with fresh placeholders from a template of
 * the current html (positional zip is safe: the ghost was restored/disposed
 * above, so live and template expose the same `.mermaid` sequence). The
 * wholesale `innerHTML` form stays for the remount path.
 */
function resetMermaidPlaceholders(el: HTMLElement): void {
  settleOpenBlockEdit()
  if (!state.result) return
  if (lastRenderWasPatch) {
    // Surgical path keeps the rest of the pane alive — a lingering ghost node
    // would desync the positional zip below, so it is RESTORED (not dropped).
    disposeGhost(true)
    const template = document.createElement('template')
    template.innerHTML = state.result.html
    const fresh = template.content.querySelectorAll('.mermaid')
    const live = el.querySelectorAll('.mermaid')
    const count = Math.min(live.length, fresh.length)
    for (let i = 0; i < count; i++) {
      if (live[i].hasAttribute('data-processed')) {
        live[i].replaceWith(document.importNode(fresh[i], true))
      }
    }
    return
  }
  // The wholesale repopulate paints from the CACHED html (no
  // newer revision) — the ghost survives it, like setAppearance's re-theme.
  repaintPanePreservingGhost(el, state.result.html)
}

async function renderMermaidInto(el: HTMLElement, scope: MermaidRunScope): Promise<void> {
  try {
    await ensureMermaidScript()
    // H3: awaiting the script load may have let a new render / appearance change supersede
    // this run. Decide what to do against the CURRENT scope immediately before touching the
    // DOM — a stale run must not inject old-theme SVGs or consume the live placeholders.
    const action = mermaidDomAction(
      mermaidRunIsCurrent(scope, currentScope()),
      mermaidPlaceholdersReady(el),
    )
    if (action === 'abort') return
    // H3: a prior stale run may have already replaced/consumed the placeholders before it was
    // caught; repopulate from the rendered HTML so THIS (current) run always has fresh nodes
    // and any stale-theme SVGs are discarded. Safe: we only reach here with
    // mermaidRendered === false, so there is no committed render to clobber.
    if (action === 'repopulate') resetMermaidPlaceholders(el)
    // Mark rendered ONLY when mermaid.run actually executed (R3) AND the run is still for
    // the current generation+theme (F5) — a stale run (placeholders replaced / theme
    // changed while we awaited) must not flag the live document as rendered.
    const ran = await injectMermaid(el, scope.theme)
    if (ran && mermaidRunIsCurrent(scope, currentScope())) {
      state.mermaidRendered = true
    }
  } catch (err) {
    state.host.log('warn', `mermaid: ${errMessage(err)}`)
  }
}

/**
 * Idempotent: injects Mermaid once, normally only while the rendered pane is the visible
 * surface. `forExport` runs the same path against the (possibly hidden) preview pane so
 * an export capture from the source surface still settles Mermaid first.
 */
function ensureMermaid(forExport = false): Promise<void> {
  if (!state.result?.needsMermaid) return Promise.resolve()
  if (!state.previewEl || state.mermaidRendered) return Promise.resolve()
  if (state.view.surface !== 'rendered' && !forExport) return Promise.resolve()
  if (mermaidInFlight) return mermaidInFlight
  const scope: MermaidRunScope = { generation: state.generation, theme: state.mermaidTheme }
  mermaidInFlight = renderMermaidInto(state.previewEl, scope).finally(() => {
    mermaidInFlight = null
    // If the generation/theme advanced while this run was in flight, it was discarded
    // above (mermaidRendered stayed false): re-run for the now-current generation (F5).
    // A run that simply found no Mermaid global leaves the scope current, so we do NOT
    // loop — only a genuinely stale scope triggers a fresh pass.
    const stale = !mermaidRunIsCurrent(scope, {
      generation: state.generation,
      theme: state.mermaidTheme,
    })
    if (stale && !state.mermaidRendered) void ensureMermaid()
  })
  return mermaidInFlight
}

/* ------------------------------- view / toolbar ---------------------------- */

function updateToolbarActive(surface: Surface): void {
  const toolbar = document.getElementById('mdpreview-toolbar')
  if (!toolbar) return
  for (const btn of Array.from(toolbar.querySelectorAll<HTMLButtonElement>('button[data-surface]'))) {
    const active = btn.dataset.surface === surface
    btn.setAttribute('aria-pressed', active ? 'true' : 'false')
    btn.classList.toggle('active', active)
  }
}

/** Switches the visible body without persisting (host-driven and internal callers). */
function applySurface(surface: Surface): void {
  state.view = { ...state.view, surface }
  if (state.previewEl) state.previewEl.hidden = surface !== 'rendered'
  if (state.sourceEl) state.sourceEl.hidden = surface !== 'source'
  updateToolbarActive(surface)
  void ensureMermaid()
}

/** Applies a full host-driven ViewState (interaction is stored; M2a acts on it). */
function applyView(view: ViewState): void {
  // Settle FIRST (O5): a view/interaction transition (editing→reading, surface swap)
  // tears down / hides the pane an open edit textarea lives in.
  settleOpenBlockEdit()
  state.view = { interaction: view.interaction, surface: view.surface }
  const editingRendered = view.interaction === 'editing' && view.surface === 'rendered'
  // B5: root affordance class — cursor:text on source-mapped blocks, link
  // pointer split, hover tint — keyed on editing+rendered ONLY.
  if (typeof document !== 'undefined') {
    document.documentElement.classList.toggle('mdpreview-editing', editingRendered)
  }
  // A3: a queued open only makes sense in editing+rendered.
  if (!editingRendered) dropQueuedOpen('the view left editing+rendered')
  // Entering/leaving the editing interaction rescopes announcements (M3 a11y).
  updateRootAriaLive()
  applySurface(view.surface)
}

/**
 * P0.6 (the re-entrancy rule is load-bearing): re-render the STALE
 * source pane synchronously, ONLY from user/host-driven surface switches
 * (`setMode`, the toolbar toggle) OUTSIDE any render call stack. The render
 * path itself only ever MARKS stale. Bookkeeping is surgical: ONLY sourceHtml
 * changes — `renderToHTML` is deterministic, so the html/prevBlocks cache stays
 * valid and neither the pane nor the Mermaid generation is touched.
 */
function refreshSourcePaneIfStale(surface: Surface): void {
  if (surface !== 'source' || !state.sourcePaneStale) return
  const renderer = globalThis.mdpreviewRenderer
  if (!renderer || !state.lastRequest || !state.sourceEl || !state.result) return
  try {
    const fresh = renderer.renderToHTML(state.lastRequest) // source: true (default)
    state.sourceEl.innerHTML = fresh.sourceHtml
    state.result = { ...state.result, sourceHtml: fresh.sourceHtml }
    state.sourcePaneStale = false
  } catch (err) {
    state.host.log('warn', `stale source re-render failed: ${errMessage(err)}`)
  }
}

/**
 * Should the toolbar offer the "Open in MD Preview" hand-off button? Only a host
 * that shows the web toolbar but did NOT grant editing — i.e. the read-only appex
 * (the app's document window edits in place and uses native chrome). Strict
 * booleans, never truthiness — capabilities cross the untyped bridge. Pure,
 * exported for the Node unit tests.
 */
export function showOpenInAppButton(capabilities: HostCapabilities): boolean {
  return capabilities.webToolbar === true && capabilities.editing === false
}

/**
 * Idempotently add/remove the Open-in-app button so the toolbar tracks the
 * CURRENT capabilities even though the surface toggles are built only once.
 * Clicking posts `requestOpenInApp`; the appex host attempts the app hand-off
 * (best-effort `extensionContext.open`, else Open-With instructions).
 */
function ensureOpenInAppButton(toolbar: HTMLElement, capabilities: HostCapabilities): void {
  const existing = document.getElementById('mdpreview-open-in-app')
  if (!showOpenInAppButton(capabilities)) {
    existing?.remove()
    return
  }
  if (existing) return
  const btn = document.createElement('button')
  btn.type = 'button'
  btn.id = 'mdpreview-open-in-app'
  btn.className = 'mdpreview-open-in-app'
  btn.textContent = 'Open in MD Preview'
  btn.addEventListener('click', () => state.host.requestOpenInApp())
  toolbar.appendChild(btn)
}

/**
 * Builds (once) or hides the in-content toolbar, gated on the host's `webToolbar`
 * capability — hosts with native chrome (the app document window) suppress it.
 */
function ensureToolbar(capabilities: HostCapabilities): void {
  const toolbar = document.getElementById('mdpreview-toolbar')
  if (!toolbar) return
  if (!capabilities.webToolbar) {
    toolbar.setAttribute('hidden', '')
    return
  }
  toolbar.removeAttribute('hidden')
  if (!toolbarBuilt) {
    toolbarBuilt = true
    // A11y (M3): name the group; the buttons' visible text ("Rendered"/"Source"/
    // "Open in MD Preview") is each button's accessible name, and aria-pressed is
    // kept in sync by updateToolbarActive.
    toolbar.setAttribute('role', 'toolbar')
    toolbar.setAttribute('aria-label', 'Markdown preview')
    toolbar.replaceChildren()
    for (const s of ['rendered', 'source'] as const) {
      const btn = document.createElement('button')
      btn.type = 'button'
      btn.className = 'mdpreview-toggle'
      btn.dataset.surface = s
      btn.textContent = s === 'rendered' ? 'Rendered' : 'Source'
      // User-driven toggle → switch AND notify the host (which persists surface only).
      // Toolbar clicks run OUTSIDE any render stack → the one place (with setMode)
      // a stale source pane may re-render synchronously before reveal (P0.6).
      btn.addEventListener('click', () => {
        refreshSourcePaneIfStale(s)
        applySurface(s)
        state.host.notifyModeChanged(state.view)
      })
      toolbar.appendChild(btn)
    }
  }
  ensureOpenInAppButton(toolbar, capabilities)
}

/* ------------------------------ link handling ------------------------------ */

function ensureLinkInterception(root: HTMLElement): void {
  if (linkInterceptionBound) return
  linkInterceptionBound = true
  root.addEventListener('click', (ev: MouseEvent) => {
    const target = ev.target
    if (!(target instanceof Element)) return
    // Typed as Element (not HTMLAnchorElement) so the SVG-anchor branch below is reachable:
    // closest('a') can return an SVGAElement at runtime, which TS's overload omits (R6).
    const anchor: Element | null = target.closest('a')
    if (!anchor) return
    // Links never navigate in-panel.
    ev.preventDefault()
    // B5 link split (bound before the block-edit listener, so this runs first):
    // in editing+rendered a PLAIN click on a link inside a source-mapped block is
    // an EDIT-OPEN intent — leave it to the block-edit listener on this same
    // root; ⌘-click (and reading mode, and non-editable links) follows the link.
    if (
      linkClickAction(state.view, ev.metaKey, anchor.closest('[data-source-start]') !== null) ===
      'edit'
    ) {
      return
    }
    if (anchor instanceof HTMLAnchorElement) {
      // HTMLAnchorElement.protocol/.href are resolved & well-defined; openExternal
      // re-validates the scheme allowlist before handing off to the host.
      const protocol = anchor.protocol.toLowerCase()
      if (protocol === 'http:' || protocol === 'https:' || protocol === 'mailto:') {
        state.host.openExternal(anchor.href)
      }
    } else {
      // SVG <a> (SVGAElement) has no HTMLAnchorElement semantics — `.protocol`/`.href`
      // are unreliable. Read the raw attribute and run it through the same URL validator (R6).
      const href = anchor.getAttribute('href')
      if (href && isAllowedExternalUrl(href)) state.host.openExternal(href)
    }
    // Otherwise (wikilink, tag, in-page "#…", placeholder chip) → non-navigating no-op.
  })
}

/* --------------------------------- render ---------------------------------- */

function mountContent(root: HTMLElement, result: RenderResult): void {
  // Pane-resetting path (A2): any pending ghost node is destroyed with the pane.
  disposeGhost()
  const previousSource = state.sourceEl
  root.replaceChildren()
  const preview = document.createElement('div')
  preview.className = 'mdpreview-preview markdown-body'
  preview.innerHTML = result.html
  // P0.6: `sourceHtml === ''` is the "stale, keep previous source pane DOM"
  // sentinel — a remount must NOT blank the pane; the previous element is
  // re-adopted verbatim (the caller marks sourcePaneStale).
  let source: HTMLElement
  if (result.sourceHtml === '' && previousSource) {
    source = previousSource
  } else {
    source = document.createElement('div')
    source.className = 'mdpreview-source'
    source.innerHTML = result.sourceHtml
  }
  root.append(preview, source)
  state.previewEl = preview
  state.sourceEl = source
  ensureLinkInterception(root)
  ensureBlockEditInterception(root)
}

/* ------------------------------ patch path (A1) ------------------------------ */

/**
 * A1 patch eligibility — pure, exported for the Node tests: patch ONLY when ALL
 * hold, else full mountContent. Full remount stays for: first render, host
 * render(), Path B, export temp renders, appearance/mermaid-theme changes,
 * fallback, and post-patch invariant failure.
 */
export function patchEligibility(args: {
  reason: 'full' | 'apply'
  hasPrevResult: boolean
  hasPrevBlocks: boolean
  paneMounted: boolean
  preRendered: boolean
  appearanceUnchanged: boolean
  mermaidThemeUnchanged: boolean
}): boolean {
  return (
    args.reason === 'apply' &&
    args.hasPrevResult &&
    args.hasPrevBlocks &&
    args.paneMounted &&
    !args.preRendered &&
    args.appearanceUnchanged &&
    args.mermaidThemeUnchanged
  )
}

/**
 * Compare the post-patch invariant sequences — pure, exported for the tests:
 * the (start,end) pairs walked from the live pane must equal the pairs from the
 * parsed next `<template>` at ALL mapped depths (never just top level).
 */
export function sourceRangeSequencesEqual(
  live: ReadonlyArray<readonly [string, string]>,
  next: ReadonlyArray<readonly [string, string]>,
): boolean {
  if (live.length !== next.length) return false
  for (let i = 0; i < live.length; i++) {
    if (live[i][0] !== next[i][0] || live[i][1] !== next[i][1]) return false
  }
  return true
}

/**
 * Extract the ordered (data-source-start, data-source-end) sequence at all
 * depths (querySelectorAll = document order = pre-order). The ghost/edit
 * subtree is EXCLUDED: a textarea cannot host attributed elements,
 * but the guard is kept structural — anything inside a `.mdpreview-block-editor`
 * ancestor is skipped — so a future editor shape cannot silently re-open the
 * li-with-sublist permanent-remount failure mode.
 */
function extractSourceRanges(root: ParentNode): Array<[string, string]> {
  const out: Array<[string, string]> = []
  for (const el of Array.from(root.querySelectorAll('[data-source-start][data-source-end]'))) {
    if (el.closest('.mdpreview-block-editor')) continue
    out.push([el.getAttribute('data-source-start') ?? '', el.getAttribute('data-source-end') ?? ''])
  }
  return out
}

/** Collect `selector` matches under `root` INCLUDING root itself when it matches. */
function collectWithSelf(root: Element, selector: string): Element[] {
  const out: Element[] = []
  if (root.matches(selector)) out.push(root)
  out.push(...Array.from(root.querySelectorAll(selector)))
  return out
}

/**
 * A `keep` op's live-state resync (A1, locked): stale `data-source-*` is SILENT
 * SOURCE CORRUPTION (the validator's bounds checks cannot catch it), so both
 * attrs are re-stamped AT ALL DEPTHS from the next template; transient
 * `tabindex="-1"` focus stamps are stripped (P0.4 "next patch" edge). Flat
 * positional zips are safe on a KEEP: the normalized HTML is identical, and
 * live-only mutations (Mermaid SVGs, KaTeX) never add attributed elements.
 * Editor subtrees are excluded — belt and suspenders, since the
 * ghost pane is force-replaced, never kept.
 *
 * Checkbox `.checked` / details `.open` are deliberately NOT
 * resynced here. A keep is byte-identical modulo `data-source-*`, so the
 * template carries no NEW state — forcing the live properties back to the
 * template attributes only discarded the USER's toggles (an expanded
 * `<details>`) whenever an UNRELATED block was edited. Replace ops get fresh
 * template nodes anyway. B6 (checkbox toggle, v1.2.1) must re-introduce a
 * resync path gated on ACTUAL optimistic mutations, never a blanket keep-stomp.
 */
function resyncKeptBlock(live: Element, tpl: Element): void {
  const liveMapped = collectWithSelf(live, '[data-source-start]').filter(
    (el) => !el.closest('.mdpreview-block-editor'),
  )
  const tplMapped = collectWithSelf(tpl, '[data-source-start]')
  const mappedCount = Math.min(liveMapped.length, tplMapped.length)
  for (let i = 0; i < mappedCount; i++) {
    const start = tplMapped[i].getAttribute('data-source-start')
    const end = tplMapped[i].getAttribute('data-source-end')
    if (start !== null) liveMapped[i].setAttribute('data-source-start', start)
    if (end !== null) liveMapped[i].setAttribute('data-source-end', end)
  }
  for (const el of collectWithSelf(live, '[tabindex="-1"]')) {
    if (!el.closest('.mdpreview-block-editor')) el.removeAttribute('tabindex')
  }
}

/**
 * A1 post-commit focus: the patched-in replacement block receives keyboard
 * focus (transient tabindex + preventScroll; the stamp is removed on blur or by
 * the next patch's keep-resync / the export stripper).
 */
function focusPatchedBlock(el: Element): void {
  el.setAttribute('tabindex', '-1')
  el.addEventListener(
    'blur',
    () => {
      el.removeAttribute('tabindex')
    },
    { once: true },
  )
  try {
    ;(el as HTMLElement).focus({ preventScroll: true })
  } catch {
    /* focus is best-effort */
  }
}

/**
 * Apply the block diff to the live pane (A1 part 2). Returns true on success;
 * false = fall back to a full mountContent (post-patch invariant failure or any
 * thrown DOM error — the pane is then rebuilt wholesale, which is always safe).
 *
 * Contract (locked): the NEW html arrives as an inert `<template>` (never diff
 * live DOM); ops address live `previewEl.children` by ORIGINAL prev index (the
 * snapshot below); `previewEl` node identity is preserved (a patch never calls
 * mountContent). The ghost pane is FORCE-REPLACED regardless of equality (A2 —
 * rejected-edit reconvergence re-pushes identical content) and the ghost is
 * disposed by that replacement (disposal rides arriving CONTENT, never the
 * advisory outcome channel).
 */
function patchContent(
  previewEl: HTMLElement,
  prevBlocks: string[],
  nextBlocks: string[],
  template: HTMLTemplateElement,
  result: RenderResult,
): boolean {
  try {
    const { ops, indexMap } = diffBlocks(prevBlocks, nextBlocks)
    const ghost = state.ghost
    const hadGhost = ghost !== null
    const live = Array.from(previewEl.children) // prev-index coordinate snapshot
    const tpl = template.content.children
    const cloneNext = (nextIndex: number): Element =>
      document.importNode(tpl.item(nextIndex) as Element, true)

    // Scroll anchor (B4/A1): the ghost/edited block's viewport top — first
    // changed block when no ghost (external apply). Re-aligned after the ops.
    const anchorPrev =
      ghost !== null
        ? ghost.paneIndex
        : (ops.find((op) => op.kind !== 'keep' && op.kind !== 'insert') as
            | { prevIndex: number }
            | undefined)?.prevIndex ?? null
    const anchorTop =
      anchorPrev !== null && anchorPrev < live.length ? rectTop(live[anchorPrev]) : null

    let mermaidTouched = false
    const touch = (prevIndex: number | null, nextIndex: number | null): void => {
      // Generation bumps ONLY when a non-keep op's html contains Mermaid on
      // EITHER side (old or new) — kept diagrams keep their rendered SVGs.
      if (
        (prevIndex !== null && containsMermaid(prevBlocks[prevIndex] ?? '')) ||
        (nextIndex !== null && containsMermaid(nextBlocks[nextIndex] ?? ''))
      ) {
        mermaidTouched = true
      }
    }
    let ghostReplacement: Element | null = null

    // Replacements/keeps/removes first (all in the prev coordinate the live
    // snapshot pins); inserts after — their shared `atPrev` anchor is a suffix
    // keep (or end-of-pane), which the middle-window ops never touch.
    for (const op of ops) {
      if (op.kind === 'keep') {
        if (ghost !== null && op.prevIndex === ghost.paneIndex) {
          const next = cloneNext(op.nextIndex)
          live[op.prevIndex].replaceWith(next) // A2 force-replace on equality
          ghostReplacement = next
          touch(op.prevIndex, op.nextIndex)
        } else {
          resyncKeptBlock(live[op.prevIndex], tpl.item(op.nextIndex) as Element)
        }
      } else if (op.kind === 'replace') {
        const next = cloneNext(op.nextIndex)
        live[op.prevIndex].replaceWith(next)
        if (ghost !== null && op.prevIndex === ghost.paneIndex) ghostReplacement = next
        touch(op.prevIndex, op.nextIndex)
      } else if (op.kind === 'remove') {
        live[op.prevIndex].remove()
        touch(op.prevIndex, null)
      }
    }
    for (const op of ops) {
      if (op.kind !== 'insert') continue
      const ref = op.atPrev < live.length ? live[op.atPrev] : null
      previewEl.insertBefore(cloneNext(op.nextIndex), ref)
      touch(null, op.nextIndex)
    }

    // The ghost node went with its pane (replace/remove above) — drop the record.
    if (hadGhost) disposeGhost()

    // Post-patch invariant (A1): live (start,end) sequence at all depths ===
    // template sequence at all mapped depths; mismatch → log + full remount.
    if (!sourceRangeSequencesEqual(extractSourceRanges(previewEl), extractSourceRanges(template.content))) {
      state.host.log(
        'error',
        'post-patch invariant failed: data-source sequence diverged from the render — remounting',
      )
      return false
    }

    // Mermaid, atomic with the patch (A1): state DERIVED from the live pane,
    // generation bumped only for touched diagrams.
    if (mermaidTouched) state.generation += 1
    state.mermaidRendered = !mermaidPlaceholdersReady(previewEl)

    // Scroll: anchor correction replaces the raw scrollTop restore here.
    if (anchorTop !== null && anchorPrev !== null) {
      const nextIndex = indexMap.get(anchorPrev)
      const anchorAfter =
        nextIndex !== undefined ? previewEl.children.item(nextIndex) : previewEl.children.item(0)
      if (anchorAfter) correctScrollDelta(anchorTop, anchorAfter)
    }
    pendingScrollTop = null // the fallback restore must not ALSO fire

    // Focus (A1): after a commit, target the patched-in replacement block; the
    // root only when the edited block was removed. External applies never steal focus.
    if (hadGhost) {
      pendingFocusRoot = false
      if (ghostReplacement) {
        focusPatchedBlock(ghostReplacement)
      } else {
        const root = document.getElementById('mdpreview-root')
        if (root) {
          try {
            root.focus({ preventScroll: true })
          } catch {
            /* best-effort */
          }
        }
      }
    }

    // A3: relocate (or implicitly drop) a queued open whose element was replaced.
    remapQueuedOpenAfterPatch(indexMap, previewEl)

    // P0.6 source pane: fresh sourceHtml → wholesale update (hidden pane, cheap);
    // '' → LEAVE the DOM untouched (the caller marks sourcePaneStale).
    if (result.sourceHtml !== '' && state.sourceEl) {
      state.sourceEl.innerHTML = result.sourceHtml
    }
    return true
  } catch (err) {
    state.host.log('error', `patch failed (${errMessage(err)}) — remounting`)
    return false
  }
}

function finishRender(start: number, result: RenderResult): void {
  const done = (): void => {
    state.host.notifyRendered({
      type: 'rendered',
      height: Math.ceil(document.documentElement.scrollHeight),
      hasMermaid: result.needsMermaid,
      durationMs: Math.round(now() - start),
    })
  }
  ensureMermaid().then(done, done)
}

/* ------------------------- inbound request validation ---------------------- */

const INTERACTIONS = new Set<Interaction>(['reading', 'editing'])
const SURFACES = new Set<Surface>(['rendered', 'source'])
const APPEARANCES = new Set<Appearance>(['light', 'dark'])
const PRESETS = new Set<FlavorPreset>(['smart-superset', 'github-like', 'commonmark-strict'])
const FRONTMATTER_MODES = new Set<FrontmatterMode>(['table', 'raw', 'hidden'])
/** Locked supported math-delimiter identifiers (mirrors katex-prerender's buildConfig). */
const SUPPORTED_MATH_DELIMITERS = new Set(['$', '$$', '\\(', '\\[', '```math'])
/** Curated theme id stem — a safe filename fragment for `themes/<id>.css` (F7). */
const THEME_ID_RE = /^[a-z0-9-]{1,64}$/
/** Per-render authority token interpolated into asset URLs (F6). */
const RENDER_TOKEN_RE = /^[a-z0-9-]{16,128}$/

function isObject(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null
}

/** Object whose every own enumerable value is a string (e.g. `assetMap`) (F7). */
function isStringRecord(v: unknown): boolean {
  if (!isObject(v) || Array.isArray(v)) return false
  for (const key of Object.keys(v)) {
    if (typeof v[key] !== 'string') return false
  }
  return true
}

/** Structural check of a v2 {@link ViewState}: BOTH enums must be valid. */
function isValidViewState(v: unknown): boolean {
  if (!isObject(v)) return false
  return (
    INTERACTIONS.has(v.interaction as Interaction) &&
    SURFACES.has(v.surface as Surface)
  )
}

/** Structural check of {@link HostCapabilities}: exactly three validated booleans. */
function isValidCapabilities(c: unknown): boolean {
  if (!isObject(c)) return false
  return (
    typeof c.editing === 'boolean' &&
    typeof c.export === 'boolean' &&
    typeof c.webToolbar === 'boolean'
  )
}

/** Deep structural check of a {@link RenderStats} block (F7). */
function isValidRenderStats(s: unknown): boolean {
  if (!isObject(s)) return false
  return (
    typeof s.renderMs === 'number' &&
    typeof s.bytes === 'number' &&
    typeof s.truncated === 'boolean' &&
    typeof s.mathCount === 'number' &&
    typeof s.mermaidCount === 'number'
  )
}

function isValidFlavorProfile(p: unknown): boolean {
  if (!isObject(p)) return false
  return (
    typeof p.gfm === 'boolean' &&
    typeof p.obsidian === 'boolean' &&
    typeof p.math === 'boolean' &&
    typeof p.mermaid === 'boolean' &&
    typeof p.preset === 'string' &&
    PRESETS.has(p.preset as FlavorPreset)
  )
}

/** Structural check of a pre-rendered Path-B payload before we trust/inject it (F7:
 * deep `stats` check + every `assetRefs` entry is a string). */
function isValidRenderResult(r: unknown): boolean {
  if (!isObject(r)) return false
  return (
    typeof r.html === 'string' &&
    typeof r.sourceHtml === 'string' &&
    typeof r.needsMermaid === 'boolean' &&
    typeof r.mermaidTheme === 'string' &&
    isObject(r.properties) &&
    isValidRenderStats(r.stats) &&
    Array.isArray(r.assetRefs) &&
    r.assetRefs.every((x) => typeof x === 'string')
  )
}

/**
 * The shared documentRevision constraint — a non-negative safe integer (the
 * authoritative staleness key). Used by both the inbound-request validator and
 * `applyDocumentText`. Exported pure for the Node unit tests.
 */
export function documentRevisionError(revision: unknown): string | null {
  return typeof revision === 'number' && Number.isSafeInteger(revision) && revision >= 0
    ? null
    : 'invalid documentRevision'
}

/**
 * Hand-written runtime validator for the inbound {@link RenderRequest} (R5, tightened by
 * F6/F7; v2 shape). The shapes cross an untyped Native -> Web boundary, so we reject
 * malformed input rather than let it blow up mid-render. Returns a human-readable reason,
 * or `null` when the request is sound. (`schemaVersion` is checked separately first;
 * `host.openExternal` keeps its own allowlist.) Exported so the boundary contract is
 * unit-testable.
 */
export function validateRenderRequest(req: unknown): string | null {
  if (!isObject(req)) return 'request is not an object'
  if (!isValidViewState(req.view)) return 'invalid view'
  if (!isValidCapabilities(req.capabilities)) return 'invalid capabilities'
  const revisionError = documentRevisionError(req.documentRevision)
  if (revisionError) return revisionError
  // inputTruncated: the native host's truncation signal, relayed into stats.truncated.
  if (typeof req.inputTruncated !== 'boolean') return 'invalid inputTruncated'
  if (!APPEARANCES.has(req.appearance as Appearance)) return `invalid appearance: ${String(req.appearance)}`
  if (!isValidFlavorProfile(req.flavorProfile)) return 'invalid flavorProfile'
  // theme: safe id stem (drives `themes/<id>.css`) + customCss string (F7).
  if (
    !isObject(req.theme) ||
    typeof req.theme.id !== 'string' ||
    !THEME_ID_RE.test(req.theme.id) ||
    typeof req.theme.customCss !== 'string'
  ) {
    return 'invalid theme'
  }
  // renderToken: locked charset/length — interpolated into asset URLs (F6).
  if (typeof req.renderToken !== 'string' || !RENDER_TOKEN_RE.test(req.renderToken)) {
    return 'invalid renderToken'
  }
  // settings: frontmatter enum + mathDelimiters all from the supported set (F7).
  if (
    !isObject(req.settings) ||
    !FRONTMATTER_MODES.has(req.settings.frontmatter as FrontmatterMode) ||
    !Array.isArray(req.settings.mathDelimiters) ||
    !req.settings.mathDelimiters.every(
      (d) => typeof d === 'string' && SUPPORTED_MATH_DELIMITERS.has(d),
    )
  ) {
    return 'invalid settings'
  }
  // assetMap (when present) must be a flat string→string record — its values are
  // interpolated as data: URIs (F7).
  if (req.assetMap != null && !isStringRecord(req.assetMap)) return 'invalid assetMap'
  if (req.preRendered != null && !isValidRenderResult(req.preRendered)) return 'invalid preRendered'
  if (req.preRendered == null && typeof req.markdown !== 'string') return 'missing markdown'
  // Editing is capability-gated AND requires the raw markdown (the editable buffer):
  // a preRendered-only (Path B) payload has no source to edit against.
  const view = req.view as unknown as ViewState
  if (view.interaction === 'editing') {
    const caps = req.capabilities as unknown as HostCapabilities
    if (!caps.editing) return 'editing view without editing capability'
    // Path B payloads are read-only by construction: no loaded renderer to re-render
    // with after an edit, so an editing view can never ride on preRendered.
    if (req.preRendered != null) return 'editing view does not support preRendered'
    if (typeof req.markdown !== 'string') return 'editing view requires markdown'
  }
  return null
}

/** Best-effort plaintext source for the fallback pane (markdown may be malformed/absent). */
function fallbackText(req: unknown): string {
  return isObject(req) && typeof req.markdown === 'string' ? req.markdown : ''
}

/**
 * Single fallback path for schema/validation/render failures: plaintext body + notifyError
 * AND notifyRendered, so the native caller never hangs or mis-sizes waiting for a render
 * that won't arrive (R4).
 */
function fallbackRender(root: HTMLElement, req: unknown, start: number, stage: string, message: string): void {
  // The fallback replaces the pane wholesale: the ghost node dies with it and
  // the block cache no longer describes the DOM (no patch may run against it).
  disposeGhost()
  // C1: EVERY pointer into the replaced pane must die with it, not just the
  // ghost/cache — a queued open could only fire against destroyed nodes, and a
  // stale previewEl would let prepareExportHTML serialize DETACHED DOM that is
  // no longer what's on screen. Null previewEl/sourceEl/result so the export
  // capture fails its 'nothing rendered' gate instead; bump the generation so
  // an in-flight Mermaid run aborts (F5) rather than committing into the dead
  // pane (its finally-side re-run no-ops: result is null); clear
  // sourcePaneStale (there is no source pane left to refresh). The cycle is
  // deliberately NOT completed here: fallback RESOLVES renderDocument, so an
  // apply-path caller's completion wiring (applyDocumentText's `done(true)` →
  // completeCycleNow + drainQueuedOpen) still runs after this returns.
  dropQueuedOpen('the render fell back to plaintext')
  state.previewEl = null
  state.sourceEl = null
  state.result = null
  state.prevBlocks = null
  state.mermaidRendered = false
  state.generation += 1
  state.sourcePaneStale = false
  lastRenderWasPatch = false
  plainTextFallback(root, fallbackText(req))
  state.host.notifyError({ type: 'error', stage, message })
  state.host.notifyRendered({
    type: 'rendered',
    height: Math.ceil(document.documentElement.scrollHeight),
    hasMermaid: false,
    durationMs: Math.round(now() - start),
  })
}

/* --------------------------------- render ---------------------------------- */

/**
 * Resolves `true` only when a REAL render committed; `false` when
 * the request fell back to plaintext (or no root exists). The fallback paths
 * swallow their errors by design (R4: the host always gets error + rendered),
 * so without this signal an apply-path caller would misclassify a fallen-back
 * apply as success and drain its queued open against a revision that never
 * mounted. Rejection stays reserved for genuine throws (e.g. settle).
 */
async function renderDocument(req: RenderRequest, reason: 'full' | 'apply' = 'full'): Promise<boolean> {
  // Settle FIRST: this path replaces the pane DOM (wholesale or patched).
  settleOpenBlockEdit()
  const start = now()
  const root = document.getElementById('mdpreview-root')
  if (!root) {
    state.host.notifyError({ type: 'error', stage: 'init', message: 'missing #mdpreview-root' })
    return false
  }

  // Runtime schema-version guard → plain-text fallback + error + rendered (R4/R8 runtime arm).
  if (!isObject(req) || req.schemaVersion !== SCHEMA_VERSION) {
    fallbackRender(root, req, start, 'schema', `unsupported schemaVersion: ${String(isObject(req) ? req.schemaVersion : req)}`)
    return false
  }

  // Full inbound validation of the untyped Native -> Web payload (R5).
  const invalid = validateRenderRequest(req)
  if (invalid) {
    fallbackRender(root, req, start, 'validate', invalid)
    return false
  }

  // Scope aria-live BEFORE any DOM mutation below: an edit-driven re-render
  // (editing interaction / busy cycle) must not announce itself (M3 a11y).
  root.setAttribute('aria-live', ariaLiveValue(req.view.interaction, !cycleIsIdle(state.cycle)))

  // P0.6: apply-cycle renders skip the (hidden) source pane's
  // full-document hljs pass — ONLY when the source surface is not showing.
  const wantSource = reason !== 'apply' || req.view.surface === 'source'

  let result: RenderResult
  try {
    if (req.preRendered) {
      result = req.preRendered
    } else {
      // Path A: inject the renderer bundle on demand (never loaded by preview.html) (R2).
      await ensureRendererLoaded()
      const renderer = globalThis.mdpreviewRenderer
      if (!renderer) throw new Error('renderer bundle not loaded')
      result = wantSource ? renderer.renderToHTML(req) : renderer.renderToHTML(req, { source: false })
    }
  } catch (err) {
    fallbackRender(root, req, start, 'render', errMessage(err))
    return false
  }

  // A1 eligibility — decided against the PREVIOUS state, before it is replaced.
  const prevBlocks = state.prevBlocks
  const eligible = patchEligibility({
    reason,
    hasPrevResult: state.result !== null,
    hasPrevBlocks: prevBlocks !== null,
    paneMounted: state.previewEl !== null && root.contains(state.previewEl),
    preRendered: req.preRendered != null,
    appearanceUnchanged: req.appearance === state.appearance,
    mermaidThemeUnchanged:
      (result.mermaidTheme || mermaidThemeForAppearance(req.appearance)) === state.mermaidTheme,
  })

  state.result = result
  state.lastRequest = req
  // The validated revision becomes the one every subsequent message echoes.
  state.documentRevision = req.documentRevision
  // Wholesale cache replacement — the ONLY way the markdown cache is ever updated.
  state.markdown = req.markdown ?? ''
  state.capabilities = req.capabilities
  state.appearance = req.appearance
  state.mermaidTheme = result.mermaidTheme || mermaidThemeForAppearance(req.appearance)

  // A1: parse the NEW html into an inert template ONCE — the patch ops clone
  // from it, the invariant walk reads it, and the top-level outerHTML strings
  // become the next diff's `prev` side (renderer output only, never live DOM).
  const template = document.createElement('template')
  template.innerHTML = result.html
  const nextBlocks = Array.from(template.content.children, (el) => el.outerHTML)

  ensureKatexCss(result)
  applyTheme(req.theme)
  setAppearanceClass(req.appearance)

  const patched =
    eligible && prevBlocks !== null && state.previewEl !== null
      ? patchContent(state.previewEl, prevBlocks, nextBlocks, template, result)
      : false
  if (!patched) {
    // Remount path: full reset semantics. New content → new generation: any
    // in-flight Mermaid run for the old generation can no longer commit against
    // these freshly mounted placeholders (F5). (The patch path derives both
    // surgically inside patchContent.)
    state.mermaidRendered = false
    state.generation += 1
    mountContent(root, result)
  }
  lastRenderWasPatch = patched
  state.prevBlocks = nextBlocks
  // P0.6: '' = the source pane DOM predates this revision. Fresh sourceHtml
  // clears the flag on BOTH paths (mount/patch wrote the pane above).
  state.sourcePaneStale = result.sourceHtml === ''

  ensureToolbar(req.capabilities)
  applyView(req.view)
  if (!patched) {
    // Fallback-path scroll preservation (N4-web) + root focus restore (M3): the
    // patch path replaced both with anchor correction + block-targeted focus.
    restoreScrollTop()
    restorePendingFocus(root)
  }
  finishRender(start, result)
  return true
}

/* ------------------------------ export helpers ----------------------------- */

/**
 * `stripSourceAttributes` now lives in the pure, side-effect-free
 * `../export/strip` module (export code composes it without loading the viewer);
 * re-exported here for compatibility with existing importers.
 */
export { stripSourceAttributes } from '../export/strip'

/**
 * Export is capability-gated: only a host that granted `export === true` may capture.
 * Pure (exported for the Node tests) — a strict boolean check, never truthiness.
 */
export function exportCapabilityError(
  capabilities: HostCapabilities | null | undefined,
): string | null {
  return capabilities?.export === true ? null : 'export capability not granted'
}

/**
 * Must the export capture run a Mermaid pass first? True when the document has
 * diagrams that never rendered for the current generation — e.g. the current surface
 * is 'source', so `ensureMermaid` skipped the hidden preview pane. Pure, exported.
 */
export function exportNeedsMermaidSettle(
  result: RenderResult | null,
  mermaidRendered: boolean,
): boolean {
  return result?.needsMermaid === true && !mermaidRendered
}

/**
 * Capture the rendered preview pane for export. Reject without the export
 * capability; wait (bounded) for edit-cycle convergence; run any outstanding
 * Mermaid pass against the preview pane (even when hidden behind the source
 * surface) and await its settle; await document.fonts.ready so the DOM is
 * final; then serialize a scrubbed CLONE (A1): chrome-stripped, asserted free
 * of block-editor textareas — a ghost carrying raw markdown draft text in an
 * export would be silent content corruption.
 */
async function prepareExportHTML(opts: ExportHTMLOptions = {}): Promise<string> {
  // Settle FIRST (C3#4) — before even the capability gate (locked ordering:
  // settle-then-validate). The capture below serializes the pane DOM, and an open
  // edit textarea must never survive into (or be captured by) an export: a dirty
  // edit commits (→ ghost, scrubbed + reconverged below), a clean one restores
  // its block. Settling on the refusal paths too costs nothing and guarantees
  // NO prepareExportHTML path leaves an edit open.
  const settlePostedCommit = settleOpenBlockEdit()
  const capabilityError = exportCapabilityError(state.capabilities)
  if (capabilityError) throw new Error(`prepareExportHTML: ${capabilityError}`)
  // A3: an export in flight drops the queued open and refuses new queueing —
  // a queued edit firing mid-capture would mutate the pane under the serializer.
  exportInFlight = true
  dropQueuedOpen('an export capture is in flight')
  try {
    // Capture only AFTER edit convergence (C4 fix 2, now cycle-idle — P0.2): a
    // dirty settle just posted a commit the host bounces back as an apply cycle,
    // and an already-busy cycle means the pane is about to change — either way
    // the CURRENT pane DOM is doomed, so wait (bounded — the DISTINCT timeout
    // error below, never a stale capture) for the `→ idle` edge.
    if (settlePostedCommit || !cycleIsIdle(state.cycle)) {
      await waitForCycleIdle(
        'prepareExportHTML: document apply did not settle before capture (timeout)',
      )
    }
    if (exportNeedsMermaidSettle(state.result, state.mermaidRendered)) {
      try {
        await ensureMermaid(true)
      } catch {
        /* a failed Mermaid pass leaves placeholders — still exportable */
      }
    }
    if (mermaidInFlight) {
      try {
        await mermaidInFlight
      } catch {
        /* a failed Mermaid pass leaves placeholders — still exportable */
      }
    }
    try {
      await document.fonts.ready
    } catch {
      /* fonts API unavailable — proceed with the current DOM */
    }
    const pane = state.previewEl
    if (!pane) throw new Error('prepareExportHTML: nothing rendered')
    // A1: serialize a CLONE — the scrub below must never observe (or a future
    // DOM-based scrub mutate) the live pane. Duck-typed for the structural
    // test fakes; on a real Element the clone's outerHTML equals the pane's.
    const clone =
      typeof pane.cloneNode === 'function' ? (pane.cloneNode(true) as HTMLElement) : pane
    const scrubbed = stripEditingChrome(clone.outerHTML)
    // Assert the chrome scrub: any surviving block-editor markup (live edit or
    // ghost — settle + cycle-wait above make this unreachable) is DRAFT TEXT.
    if (/class="[^"]*\bmdpreview-block-editor\b[^"]*"/.test(scrubbed)) {
      throw new Error('prepareExportHTML: a block editor survived the export scrub')
    }
    return opts.includeSourceAttrs ? scrubbed : stripSourceAttributes(scrubbed)
  } finally {
    exportInFlight = false
  }
}

/* -------------------------------- public API ------------------------------- */

function setMode(view: ViewState): void {
  // P0.6 (re-entrancy rule): setMode is HOST-driven and runs outside any render stack —
  // a stale source pane re-renders synchronously here, before the reveal.
  refreshSourcePaneIfStale(view.surface)
  applyView(view)
}

function setAppearance(a: Appearance): void {
  // Settle FIRST: the Mermaid re-theme below resets the pane's innerHTML.
  settleOpenBlockEdit()
  setAppearanceClass(a)
  state.appearance = a
  state.mermaidTheme = mermaidThemeForAppearance(a)
  // Mermaid SVGs can't re-theme in place — restore placeholders and re-run. Bump the
  // generation so any run still in flight for the prior theme is treated as stale (F5).
  if (state.result?.needsMermaid && state.previewEl) {
    // A re-theme carries NO newer content (same cached html, new
    // theme) — the ghost survives the repaint instead of dying with it.
    repaintPanePreservingGhost(state.previewEl, state.result.html)
    state.mermaidRendered = false
    state.generation += 1
    void ensureMermaid()
  }
}

/**
 * Pure decision core of `applyDocumentText`: validate the inputs against the LAST
 * validated request and stamp the new revision AND the host's CURRENT view, so the
 * re-render (which stores the built request) makes every subsequent revision-carrying
 * message echo the revision and applies the surface/interaction after remount — a
 * re-render racing a mode switch can never resurrect the stale `lastRequest.view`.
 * `view` is validated exactly like `validateRenderRequest`'s view checks: both enums
 * must be valid, and an editing interaction requires the last request's
 * `capabilities.editing`. Returns the request to re-render with, or the error to
 * report. Exported for the Node tests.
 */
export function buildDocumentTextRequest(
  last: RenderRequest | null,
  markdown: unknown,
  documentRevision: unknown,
  view: unknown,
): { request: RenderRequest; error?: undefined } | { request?: undefined; error: string } {
  if (typeof markdown !== 'string') return { error: 'markdown must be a string' }
  const revisionError = documentRevisionError(documentRevision)
  if (revisionError) return { error: revisionError }
  if (!isValidViewState(view)) return { error: 'invalid view' }
  if (!last) return { error: 'no prior render' }
  // Path B / preRendered requests are rejected — there is no loaded renderer to
  // re-render with, and the appex never edits.
  if (last.preRendered != null) return { error: 'not supported for preRendered (Path B) requests' }
  const nextView = view as unknown as ViewState
  // Editing stays capability-gated on the LAST validated grant — applyDocumentText
  // cannot escalate a read-only host into an editing view (mirrors validateRenderRequest).
  if (nextView.interaction === 'editing' && last.capabilities.editing !== true) {
    return { error: 'editing view without editing capability' }
  }
  return {
    request: {
      ...last,
      markdown,
      preRendered: null,
      documentRevision: documentRevision as number,
      // Defensive copy: never alias host-owned input into the stored request.
      view: { interaction: nextView.interaction, surface: nextView.surface },
    },
  }
}

/**
 * Replace the document text wholesale and re-render with the stored last request's
 * params, stamped with the host buffer's new authoritative revision and CURRENT view
 * (app editing path). Swift mirror: `applyDocumentText(markdown:documentRevision:view:)`.
 */
function applyDocumentText(markdown: string, documentRevision: number, view: ViewState): void {
  // Settle FIRST: the re-render below replaces the pane DOM (a dirty edit
  // commits → ghost + committing cycle; the beginApply below then resolves it).
  settleOpenBlockEdit()
  const next = buildDocumentTextRequest(state.lastRequest, markdown, documentRevision, view)
  if (next.error !== undefined) {
    // A rejected push must not move the machine (P0.2): no beginApply — a
    // pending commit stays committing until its real apply or the ghost bound.
    state.host.notifyError({ type: 'error', stage: 'applyDocumentText', message: next.error })
    return
  }
  // P0.2: `committing|idle → applying` on VALIDATION. The wire carries no
  // editId (locked applyDocumentText signature), so origin is resolved locally:
  // the ONE commit that can be in flight is ours (single mutable edit + the
  // begin gate), so a push landing while committing is treated as that commit's
  // round-trip ('blockEdit', keys carried over) — and correctness never rides
  // on this: ghost disposal and the A3 queue gate on documentRevision.
  // From idle, every validated push is 'externalApply' with the incoming keys.
  const committingEditId = state.cycle.phase === 'committing' ? state.cycle.editId : null
  stepCycle(beginApply(state.cycle, committingEditId, documentRevision), 'beginApply')
  // N4-web: capture scrollTop at the START of every apply cycle — the
  // fallback-path restore (undo/redo/revert must not jump to top on remount).
  captureScrollTop()
  // Bounded `→ idle` (shared convergence bound): a wedged render (renderer
  // injection hang) must not leave the machine applying forever. completeCycleNow
  // is idempotent — the natural completion below clears/absorbs a late timer.
  clearCycleTimeout()
  cycleTimeout = setTimeout(() => {
    state.host.log('warn', 'apply cycle timed out waiting for the render — forcing idle')
    completeCycleNow('apply timeout')
    drainQueuedOpen(null)
  }, convergenceTimeoutMs)
  const done = (ok: boolean): void => {
    // `→ idle` on render completion, success OR error (a failed render must
    // never wedge editing shut), then the A3 `applying → idle` queue drain.
    completeCycleNow(ok ? 'render complete' : 'render failed')
    drainQueuedOpen(ok ? documentRevision : null)
  }
  // Re-enter the single render path with reason 'apply' (A1): it validates,
  // patches (or remounts), replaces the markdown cache wholesale, applies the
  // stamped view after the DOM work, stores the stamped revision, and ALWAYS
  // posts the rendered handshake (the Swift webEditBusy keyed-clear edge).
  // A fallen-back render RESOLVES (R4 swallows the error into
  // plaintext) but resolves FALSE — routed to done(false) so the queue drains
  // with a null revision (the promised content never mounted), while the cycle
  // still completes either way (a failed render must never wedge editing shut).
  renderDocument(next.request, 'apply').then(
    (ok) => done(ok),
    () => done(false),
  )
}

/**
 * Host-driven entry into the SAME edit flow as click-to-edit: validate the range
 * shape (pure), then the begin gate (pure, cycle-first — P0.2), then require an
 * editable block with that EXACT `[start, end)` range in the rendered pane.
 * F4: the DEEPEST match wins — a TIGHT single-item list's `<li>` shares its
 * range with its `<ul>`, and this path must agree with the click path's
 * `closest()` (innermost); querySelectorAll is pre-order, so the LAST match is
 * the deepest. Refusals are reported via `notifyError` (stage `beginBlockEdit`).
 */
function beginBlockEdit(start: number, end: number): void {
  const refuse = (message: string): void =>
    state.host.notifyError({ type: 'error', stage: 'beginBlockEdit', message })
  const rangeError = blockEditRangeError(start, end)
  if (rangeError) {
    refuse(rangeError)
    return
  }
  const gate = beginEditGate()
  if (gate) {
    refuse(gate)
    return
  }
  const matches = state.previewEl?.querySelectorAll(
    `[data-source-start="${start}"][data-source-end="${end}"]`,
  )
  const block = matches && matches.length > 0 ? matches[matches.length - 1] : null
  if (!block) {
    refuse(`no editable block at [${start}, ${end})`)
    return
  }
  const target = resolveEditDomTarget(block)
  if (!target) {
    refuse(`no editable block at [${start}, ${end})`)
    return
  }
  // Host path = keyboard modality (B1): the system-accent focus ring shows.
  const refusal = beginBlockEditForElement(target, { start, end }, 'keyboard')
  if (refusal) refuse(refusal)
}

/* ------------------------- settleEdits (P0.8) + outcome --------------------- */

/**
 * Structured settle for save/detach (P0.8): commit-if-dirty-else-cancel an open
 * edit; report an in-flight cycle as 'pending' with the editId the caller must
 * wait on (save-boundary rule — a boolean would let ⌘S in the ghost window write pre-edit
 * bytes). An anonymous external apply (applying, null editId) has nothing to
 * key a wait on: await the bounded `→ idle` edge and re-derive — by then the
 * state is settled (or the bound forced idle) and the caller gets the truth.
 */
async function settleEdits(): Promise<SettleEditsResult> {
  const active = state.activeEdit
  if (active) {
    // Composition force-blur + the commit/cancel decision both live inside the
    // close path (B5/settleDecision); capture the editId BEFORE it clears.
    const editId = active.editId
    const posted = settleOpenBlockEdit()
    return posted ? { status: 'posted', editId } : { status: 'cancelled' }
  }
  const pending = pendingSettleForCycle(state.cycle)
  if (pending) return pending
  if (!cycleIsIdle(state.cycle)) {
    try {
      await waitForCycleIdle('settleEdits: cycle did not reach idle (timeout)')
    } catch {
      /* bounded — fall through and report whatever state remains */
    }
    // Re-derive once: the edge may have exposed a pending commit minted by a
    // settle that raced us; recursion is bounded by the single re-derivation.
    const rederived = pendingSettleForCycle(state.cycle)
    if (rederived) return rederived
  }
  return { status: 'idle' }
}

/** Valid advisory outcomes (untyped bridge — validate before acting). */
const EDIT_OUTCOMES = new Set(['applied', 'rejected', 'duplicate', 'failed'])

/**
 * ADVISORY outcome channel (P0.2): feeds the `#mdpreview-status`
 * live region and NOTHING else — it races the apply push, so it must never
 * gate state (ghost disposal / queue drops ride documentRevision instead).
 * rejected/failed → announce; applied/duplicate → clear.
 */
function notifyEditOutcome(editId: string, outcome: string): void {
  if (typeof editId !== 'string' || !EDIT_OUTCOMES.has(outcome)) {
    state.host.log('warn', `notifyEditOutcome: malformed call (${String(outcome)})`)
    return
  }
  if (outcome === 'rejected' || outcome === 'failed') {
    announceStatus(EDIT_OUTCOME_REJECTED_TEXT)
    state.host.log('info', `edit ${editId} ${outcome} by the host (advisory)`)
  } else {
    announceStatus('')
  }
}

const api: MdPreviewApi = {
  // The host calls this fire-and-forget; renderDocument is async (Path A may inject the
  // renderer bundle first), so swallow the promise here and report via the host shim.
  // Reason stays 'full' (A1): only applyDocumentText renders may patch.
  renderDocument(req: RenderRequest): void {
    void renderDocument(req)
  },
  setMode,
  setAppearance,
  applyTheme,
  applyDocumentText,
  beginBlockEdit,
  prepareExportHTML,
  settleEdits,
  notifyEditOutcome,
}

/* --------------------------------- test seam ------------------------------- */

/**
 * TEST-ONLY seam. The Node unit tests run without a DOM, so wiring invariants that pure
 * helpers alone cannot prove — every pane-resetting path settles an open block edit
 * FIRST; export is rejected without the capability — are asserted through these
 * internals. Production code never reads this object.
 */
export const __testing = {
  setHost(host: HostShim): void {
    state.host = host
  },
  setLastRequest(req: RenderRequest | null): void {
    state.lastRequest = req
  },
  /** Stage the edit-gate inputs (view/capabilities/markdown/revision) without a render. */
  setEditFixture(fixture: {
    view?: ViewState
    capabilities?: HostCapabilities
    markdown?: string
    documentRevision?: number
  }): void {
    if (fixture.view) state.view = fixture.view
    if (fixture.capabilities) state.capabilities = fixture.capabilities
    if (fixture.markdown !== undefined) state.markdown = fixture.markdown
    if (fixture.documentRevision !== undefined) state.documentRevision = fixture.documentRevision
  },
  /** Inject/clear an open block edit with a structural DOM fake (Node settle tests). */
  setOpenBlockEdit(edit: ActiveBlockEdit | null, dom: BlockEditSwapDom | null): void {
    state.activeEdit = edit
    blockEditDom = dom
    blockEditClosing = false
    resetImeState()
  },
  /** Force the edit cycle (P0.2 — replaces the setDocumentApplyPending seam). */
  setEditCycle(cycle: EditCycle): void {
    state.cycle = cycle
  },
  editCycle: (): EditCycle => state.cycle,
  /** Simulate the `→ idle` edge (render completion) releasing parked waiters. */
  completeCycle(): void {
    completeCycleNow('__testing')
  },
  cycleIdleWaiterCount: (): number => cycleIdleWaiters.length,
  /** Override the shared convergence bound (cycle/ghost/export timeout tests). */
  setConvergenceTimeout(ms: number): void {
    convergenceTimeoutMs = ms
  },
  /** The committed ghost record (A2), or null. */
  ghost: (): CommittedGhost | null => state.ghost,
  disposeGhost,
  restoreGhostOnTimeout,
  /** The queued click-through (A3), or null. Setter for the race-table tests. */
  queuedOpen: (): QueuedBlockOpen | null => state.queuedOpen,
  setQueuedOpen(queued: QueuedBlockOpen | null): void {
    state.queuedOpen = queued
  },
  drainQueuedOpen,
  /** Inject a fake `#mdpreview-status` node (Node has no DOM). */
  setStatusNode(node: { textContent: string | null } | null): void {
    statusNodeOverride = node
  },
  /** Inject a fake preview pane (export clone-scrub tests). */
  setPreviewEl(el: HTMLElement | null): void {
    state.previewEl = el
  },
  /** Inject a fake source pane + stale flag (P0.6 lazy-source tests). */
  setSourceEl(el: HTMLElement | null): void {
    state.sourceEl = el
  },
  setSourcePaneStale(stale: boolean): void {
    state.sourcePaneStale = stale
  },
  sourcePaneStale: (): boolean => state.sourcePaneStale,
  setResult(result: RenderResult | null): void {
    state.result = result
  },
  result: (): RenderResult | null => state.result,
  refreshSourcePaneIfStale,
  setExportInFlight(value: boolean): void {
    exportInFlight = value
  },
  setComposing(value: boolean): void {
    blockEditComposing = value
  },
  composing: (): boolean => blockEditComposing,
  activeBlockEdit: (): ActiveBlockEdit | null => state.activeEdit,
  pendingScrollTop: (): number | null => pendingScrollTop,
  pendingFocusRoot: (): boolean => pendingFocusRoot,
  clearPendingFocusRoot(): void {
    pendingFocusRoot = false
  },
  settleOpenBlockEditCalls: (): number => settleOpenBlockEditCalls,
  closeOpenBlockEdit,
  beginBlockEdit,
  renderDocument,
  applyDocumentText,
  setMode,
  setAppearance,
  applyTheme,
  prepareExportHTML,
  settleEdits,
  notifyEditOutcome,
  resetMermaidPlaceholders,
  resyncKeptBlock,
}

/* ---------------------------------- init ----------------------------------- */

function init(): void {
  state.host = installHostShim()
  window.mdpreview = api
  const ready = (): void => state.host.notifyReady({ type: 'ready', schemaVersion: SCHEMA_VERSION })
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', ready, { once: true })
  } else {
    ready()
  }
}

// Self-initialize in a real DOM (browser/WKWebView). Guarded so the module can be imported
// under the Node unit-test runtime (no document/window) purely for its exported helpers.
if (typeof document !== 'undefined' && typeof window !== 'undefined') {
  init()
}
