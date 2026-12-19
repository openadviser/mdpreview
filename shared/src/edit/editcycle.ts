/**
 * EditCycle state machine — PURE commit/apply lifecycle for the rendered-surface
 * editor (v1.2 plan P0.2, Bug #1). No DOM, no window, no timers: like
 * blockedit.ts, every export is deterministic decision logic the viewer hub
 * wires to real events.
 *
 * WHY one machine: today `documentApplyPending` is latched only when the host's
 * re-push ARRIVES, so between "commit posted" and "apply arrived" a second block
 * edit can open + commit against a stale revision and be silently dropped
 * (data loss). The cycle covers that whole window explicitly:
 *
 *   idle ──beginCommit──▶ committing ──beginApply──▶ applying ──complete──▶ idle
 *     └───────────────beginApply (external push, no local commit)──▶ applying
 *
 * Locked transition edges (plan P0.2):
 * - `idle → committing` happens BEFORE the notifyEditApplied post —
 *   the gate must already refuse new edits while the post is in flight.
 * - `committing → applying` when applyDocumentText VALIDATES; origin is
 *   'blockEdit' iff the incoming editId matches the committing one, else
 *   'externalApply' (an unrelated host push overtook our commit).
 * - `→ idle` on render complete (success OR error) or the bounded timeout —
 *   `complete` is therefore legal from EVERY phase (a late timer firing after
 *   natural completion is normal, never a bug).
 */

/** The one commit/apply cycle (the viewer holds exactly one, like ActiveBlockEdit). */
export type EditCycle =
  | { phase: 'idle' }
  | {
      /** Set BEFORE the notifyEditApplied post. */
      phase: 'committing'
      editId: string
      /** documentRevision the commit was minted against (staleness key). */
      sinceRevision: number
    }
  | {
      /** applyDocumentText validated; a wholesale pane re-render is imminent. */
      phase: 'applying'
      /** null for external pushes (undo/redo/revert) that carry no edit id. */
      editId: string | null
      sinceRevision: number | null
      origin: 'blockEdit' | 'externalApply'
    }

/**
 * Host validator verdict for a posted edit — ADVISORY only: it feeds
 * `role="status"` text via notifyEditOutcome and never gates cycle state (ghost
 * disposal / A3 queue-drop gate on documentRevision instead).
 */
export type ApplyOutcome = 'applied' | 'rejected' | 'duplicate' | 'failed'

/** The idle cycle — frozen so a shared reference can never be mutated in place. */
export const IDLE_CYCLE: EditCycle = Object.freeze({ phase: 'idle' })

/**
 * A transition step. `error` non-null means the requested transition was
 * ILLEGAL: `next` then holds the machine's PRIOR state unchanged — the machine
 * never jumps on a protocol violation; the hub logs `error` and carries on.
 */
export interface CycleStep {
  next: EditCycle
  error: string | null
}

function legal(next: EditCycle): CycleStep {
  return { next, error: null }
}

function illegal(cycle: EditCycle, error: string): CycleStep {
  return { next: cycle, error }
}

/**
 * `idle → committing`. Called BEFORE the notifyEditApplied post so the window
 * between "user hit commit" and "host push arrives" is fully gated (the exact
 * gap Bug #1's silent drop lived in). Illegal from committing/applying — the
 * begin-edit gate must have refused the edit that produced this commit.
 */
export function beginCommit(cycle: EditCycle, editId: string, sinceRevision: number): CycleStep {
  if (cycle.phase !== 'idle') {
    return illegal(cycle, `beginCommit while ${cycle.phase} (begin-edit gate should have refused)`)
  }
  return legal({ phase: 'committing', editId, sinceRevision })
}

/**
 * `idle|committing → applying`, called when applyDocumentText VALIDATES (never
 * on receipt — a rejected push must not move the machine).
 *
 * Origin resolution (plan P0.2): from `committing`, the apply is OUR commit's
 * round-trip iff the incoming editId matches — then the committing editId /
 * sinceRevision carry over. Any other push that lands mid-commit (undo racing a
 * commit, external revert) is 'externalApply' with the INCOMING keys: the
 * commit it overtook will reconverge via the ghost's revision gate, not here.
 * From `idle`, every validated push is 'externalApply'. Illegal from
 * `applying`: renders are applied one at a time — the hub must `complete` the
 * current cycle (render done / failed / timed out) before validating the next.
 */
export function beginApply(
  cycle: EditCycle,
  incomingEditId: string | null,
  incomingRevision: number | null,
): CycleStep {
  if (cycle.phase === 'applying') {
    return illegal(cycle, 'beginApply while applying (previous apply not completed)')
  }
  if (cycle.phase === 'committing' && incomingEditId !== null && incomingEditId === cycle.editId) {
    return legal({
      phase: 'applying',
      editId: cycle.editId,
      sinceRevision: cycle.sinceRevision,
      origin: 'blockEdit',
    })
  }
  return legal({
    phase: 'applying',
    editId: incomingEditId,
    sinceRevision: incomingRevision,
    origin: 'externalApply',
  })
}

/**
 * `any → idle`: render complete (success OR error) or the bounded timeout.
 * Deliberately total/idempotent — the timeout timer and the render-complete
 * handler can both fire for the same cycle, and a late timer after natural
 * completion must be a no-op, never an error.
 */
export function complete(_cycle: EditCycle): CycleStep {
  return legal(IDLE_CYCLE)
}

/** Is the machine idle? (A3's queue fires exactly on the `applying → idle` edge.) */
export function cycleIsIdle(cycle: EditCycle): boolean {
  return cycle.phase === 'idle'
}

/**
 * Why the cycle refuses a new begin-edit / direct open, or null when idle. The
 * string names the phase so logs and `role="status"` text can distinguish
 * "commit still posting" from "re-render in flight" (both look like lag to the
 * user; only one is waiting on the host).
 */
export function refusalForCycle(cycle: EditCycle): string | null {
  switch (cycle.phase) {
    case 'idle':
      return null
    case 'committing':
      return 'an edit commit is in flight (committing)'
    case 'applying':
      return 'a document apply is in flight (applying)'
  }
}

/**
 * Structured settleEdits() result (plan P0.8) — the JS-API return the host
 * decodes via callAsyncJavaScript (additive MdPreviewApi surface, NOT a
 * HostMessage: SCHEMA_VERSION stays 2).
 *
 * 'pending' is the reason this is a union and not a boolean: a commit already
 * in flight when settleEdits is called means the caller (save/detach) must
 * wait on THAT editId's terminal outcome — a boolean would let ⌘S in the ghost
 * window silently write pre-edit bytes (save-boundary rule).
 */
export type SettleEditsResult =
  | { status: 'idle' } // nothing open, nothing in flight
  | { status: 'cancelled' } // open edit was clean → cancelled, no post
  | { status: 'posted'; editId: string } // dirty edit just committed
  | { status: 'pending'; editId: string; phase: 'committing' | 'applying' }

/**
 * The 'pending' arm of {@link SettleEditsResult} derived from a non-idle cycle,
 * for the viewer hub's settleEdits glue. Returns null when the cycle carries no
 * waitable editId: idle (nothing to wait on — hub reports 'idle'/'cancelled'/
 * 'posted' from the settle action instead) and applying-from-externalApply with
 * a null editId (an undo/redo render; the hub awaits cycle idle, then re-derives).
 */
export function pendingSettleForCycle(cycle: EditCycle): SettleEditsResult | null {
  if (cycle.phase === 'committing') {
    return { status: 'pending', editId: cycle.editId, phase: 'committing' }
  }
  if (cycle.phase === 'applying' && cycle.editId !== null) {
    return { status: 'pending', editId: cycle.editId, phase: 'applying' }
  }
  return null
}
