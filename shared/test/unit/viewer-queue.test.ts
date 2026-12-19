/**
 * A3 queued click-through — arming gate, expected-revision derivation, and the
 * locked race table (one test per row). Node runtime; the drain/fire glue is
 * exercised with structural fakes, the DOM remap in viewer-dom.test.ts.
 */
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import {
  __testing,
  shouldArmQueuedOpen,
  queuedOpenExpectedRevision,
  queuedOpenDropReason,
  EDIT_OUTCOME_REJECTED_TEXT,
} from '../../src/bridge/viewer-entry'
import type { EditCycle } from '../../src/edit/editcycle'
import type { HostShim, ViewState } from '../../src/bridge/host-contract'

const EDITING_RENDERED: ViewState = { interaction: 'editing', surface: 'rendered' }
const READING: ViewState = { interaction: 'reading', surface: 'rendered' }

const IDLE: EditCycle = { phase: 'idle' }
const COMMITTING: EditCycle = { phase: 'committing', editId: 'edit-a', sinceRevision: 5 }
const APPLYING: EditCycle = {
  phase: 'applying',
  editId: 'edit-a',
  sinceRevision: 5,
  origin: 'blockEdit',
}

function makeHostStub(): { host: HostShim; logs: string[] } {
  const logs: string[] = []
  const host: HostShim = {
    notifyReady: () => {},
    notifyRendered: () => {},
    notifyError: () => {},
    openExternal: () => {},
    notifyModeChanged: () => {},
    notifyEditApplied: () => {},
    notifyEditBlockStarted: () => {},
    notifyEditBlockCancelled: () => {},
    requestOpenInApp: () => {},
    log: (_level, message) => logs.push(message),
  }
  return { host, logs }
}

describe('shouldArmQueuedOpen — mousedown-capture intent gate (A3)', () => {
  const base = {
    view: EDITING_RENDERED,
    cycle: IDLE,
    activeEditOpen: false,
    ghostPending: false,
    exportInFlight: false,
  }

  it('never arms when a direct open would succeed (idle, nothing open)', () => {
    expect(shouldArmQueuedOpen(base)).toBe(false)
  })

  it('arms while the cycle is committing or applying', () => {
    expect(shouldArmQueuedOpen({ ...base, cycle: COMMITTING })).toBe(true)
    expect(shouldArmQueuedOpen({ ...base, cycle: APPLYING })).toBe(true)
  })

  it('arms while a mutable edit or a ghost is pending (click-B-while-A-open)', () => {
    expect(shouldArmQueuedOpen({ ...base, activeEditOpen: true })).toBe(true)
    expect(shouldArmQueuedOpen({ ...base, ghostPending: true })).toBe(true)
  })

  it('REFUSES queueing during an export capture (locked race rule)', () => {
    expect(shouldArmQueuedOpen({ ...base, cycle: APPLYING, exportInFlight: true })).toBe(false)
  })

  it('refuses outside editing+rendered', () => {
    expect(shouldArmQueuedOpen({ ...base, cycle: APPLYING, view: READING })).toBe(false)
    expect(
      shouldArmQueuedOpen({
        ...base,
        cycle: APPLYING,
        view: { interaction: 'editing', surface: 'source' },
      }),
    ).toBe(false)
  })
})

describe('queuedOpenExpectedRevision — the promise the apply must keep (A3)', () => {
  it('while APPLYING, the in-flight apply itself satisfies the queue', () => {
    expect(queuedOpenExpectedRevision(APPLYING, 3)).toBe(5)
    // Anonymous external apply: fall back to the live document revision.
    expect(
      queuedOpenExpectedRevision(
        { phase: 'applying', editId: null, sinceRevision: null, origin: 'externalApply' },
        3,
      ),
    ).toBe(3)
  })

  it("while COMMITTING, the commit's round-trip must land (sinceRevision + 1)", () => {
    expect(queuedOpenExpectedRevision(COMMITTING, 3)).toBe(6)
  })

  it("while idle (edit open on another element), the edit's future commit must land", () => {
    expect(queuedOpenExpectedRevision(IDLE, 3)).toBe(4)
  })
})

describe('queuedOpenDropReason — the locked race table, one row per test (A3)', () => {
  const fires = {
    applySucceeded: true,
    appliedRevision: 6,
    expectedRevisionAtLeast: 6,
    elementConnected: true,
    elementInPane: true,
    viewEditingRendered: true,
    exportInFlight: false,
  }

  it('all conditions hold → fire (null)', () => {
    expect(queuedOpenDropReason(fires)).toBeNull()
    // A later revision is fine too (an external change that included ours).
    expect(queuedOpenDropReason({ ...fires, appliedRevision: 9 })).toBeNull()
  })

  it('row: apply never lands / render fails → drop', () => {
    expect(queuedOpenDropReason({ ...fires, applySucceeded: false })).toBe(
      'the document apply failed',
    )
  })

  it('row: apply rejected — revision below the promise → drop (revision gate)', () => {
    expect(queuedOpenDropReason({ ...fires, appliedRevision: 5 })).toBe(
      'the edit was rejected (revision gate)',
    )
    expect(queuedOpenDropReason({ ...fires, appliedRevision: null })).toBe(
      'the edit was rejected (revision gate)',
    )
  })

  it('row: export in flight → drop', () => {
    expect(queuedOpenDropReason({ ...fires, exportInFlight: true })).toBe(
      'an export capture is in flight',
    )
  })

  it('row: view left editing+rendered → drop', () => {
    expect(queuedOpenDropReason({ ...fires, viewEditingRendered: false })).toBe(
      'the view left editing+rendered',
    )
  })

  it('row: queued element replaced/removed with no remap → drop', () => {
    expect(queuedOpenDropReason({ ...fires, elementConnected: false })).toBe(
      'the queued block no longer exists',
    )
    expect(queuedOpenDropReason({ ...fires, elementInPane: false })).toBe(
      'the queued block no longer exists',
    )
  })
})

describe('drainQueuedOpen — completion-edge glue', () => {
  let status: { textContent: string | null }

  beforeEach(() => {
    const { host } = makeHostStub()
    __testing.setHost(host)
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: true, export: false, webToolbar: false },
      markdown: 'zero\none\n',
      documentRevision: 5,
    })
    __testing.disposeGhost()
    __testing.setEditCycle({ phase: 'idle' })
    __testing.setQueuedOpen(null)
    __testing.setOpenBlockEdit(null, null)
    status = { textContent: '' }
    __testing.setStatusNode(status)
  })

  afterEach(() => {
    __testing.setQueuedOpen(null)
    __testing.setStatusNode(null)
    __testing.setExportInFlight(false)
  })

  function queue(expected: number): void {
    __testing.setQueuedOpen({
      element: { isConnected: true } as unknown as Element,
      clientX: 1,
      clientY: 2,
      expectedRevisionAtLeast: expected,
      wasTopLevel: true,
      prevTopLevelIndex: 0,
    })
  }

  it('a rejected apply (revision below the promise) drops AND announces', () => {
    queue(6)
    __testing.drainQueuedOpen(5)
    expect(__testing.queuedOpen()).toBeNull()
    expect(status.textContent).toBe(EDIT_OUTCOME_REJECTED_TEXT)
  })

  it('a failed render drops silently (no rejection announcement)', () => {
    queue(6)
    __testing.drainQueuedOpen(null)
    expect(__testing.queuedOpen()).toBeNull()
    expect(status.textContent).toBe('')
  })

  it('a satisfied apply consumes the queue on a MICROTASK (never synchronously)', async () => {
    // A containing pane + an element whose live attrs vanished: the fire runs
    // on a microtask and aborts at the attr re-read — the observable contract
    // is: still queued synchronously, consumed after the microtask, no throw.
    __testing.setPreviewEl({ contains: () => true } as unknown as HTMLElement)
    try {
      __testing.setQueuedOpen({
        element: { isConnected: true, closest: () => null } as unknown as Element,
        clientX: 1,
        clientY: 2,
        expectedRevisionAtLeast: 6,
        wasTopLevel: true,
        prevTopLevelIndex: 0,
      })
      __testing.drainQueuedOpen(6)
      expect(__testing.queuedOpen()).not.toBeNull()
      await Promise.resolve()
      expect(__testing.queuedOpen()).toBeNull()
    } finally {
      __testing.setPreviewEl(null)
    }
  })

  it('a drain with no queue is a no-op', () => {
    expect(() => __testing.drainQueuedOpen(9)).not.toThrow()
    expect(__testing.queuedOpen()).toBeNull()
  })
})
