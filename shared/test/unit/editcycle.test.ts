import { describe, it, expect } from 'vitest'
import {
  IDLE_CYCLE,
  beginCommit,
  beginApply,
  complete,
  cycleIsIdle,
  refusalForCycle,
  pendingSettleForCycle,
  type EditCycle,
  type ApplyOutcome,
  type SettleEditsResult,
} from '../../src/edit/editcycle'

const EDIT_ID = 'edit-0123456789abcdef'
const OTHER_ID = 'edit-fedcba9876543210'

function committing(): EditCycle {
  const step = beginCommit(IDLE_CYCLE, EDIT_ID, 7)
  expect(step.error).toBeNull()
  return step.next
}

function applying(): EditCycle {
  const step = beginApply(committing(), EDIT_ID, 8)
  expect(step.error).toBeNull()
  return step.next
}

describe('EditCycle transitions — idle → committing → applying → idle', () => {
  it('beginCommit from idle carries editId + sinceRevision (set BEFORE the post)', () => {
    const step = beginCommit(IDLE_CYCLE, EDIT_ID, 7)
    expect(step.error).toBeNull()
    expect(step.next).toEqual({ phase: 'committing', editId: EDIT_ID, sinceRevision: 7 })
  })

  it('beginCommit is illegal while committing or applying — machine holds its state', () => {
    for (const cycle of [committing(), applying()]) {
      const step = beginCommit(cycle, OTHER_ID, 9)
      expect(step.error).not.toBeNull()
      expect(step.next).toBe(cycle) // prior state, never a jump
    }
  })

  it("beginApply from committing with the MATCHING editId is origin 'blockEdit' carrying the commit keys", () => {
    const step = beginApply(committing(), EDIT_ID, 8)
    expect(step.error).toBeNull()
    expect(step.next).toEqual({
      phase: 'applying',
      editId: EDIT_ID,
      sinceRevision: 7, // the COMMITTING revision, not the incoming one
      origin: 'blockEdit',
    })
  })

  it("beginApply from committing with a DIFFERENT (or null) editId is 'externalApply' with the incoming keys", () => {
    const other = beginApply(committing(), OTHER_ID, 8)
    expect(other.error).toBeNull()
    expect(other.next).toEqual({
      phase: 'applying',
      editId: OTHER_ID,
      sinceRevision: 8,
      origin: 'externalApply',
    })
    const anonymous = beginApply(committing(), null, 8)
    expect(anonymous.error).toBeNull()
    expect(anonymous.next).toEqual({
      phase: 'applying',
      editId: null,
      sinceRevision: 8,
      origin: 'externalApply',
    })
  })

  it("beginApply from idle (host push, no local commit) is 'externalApply'", () => {
    const step = beginApply(IDLE_CYCLE, null, 3)
    expect(step.error).toBeNull()
    expect(step.next).toEqual({
      phase: 'applying',
      editId: null,
      sinceRevision: 3,
      origin: 'externalApply',
    })
  })

  it('beginApply while applying is illegal (one apply at a time)', () => {
    const cycle = applying()
    const step = beginApply(cycle, OTHER_ID, 9)
    expect(step.error).not.toBeNull()
    expect(step.next).toBe(cycle)
  })

  it('complete returns to idle from every phase (render done, render error, bounded timeout)', () => {
    for (const cycle of [committing(), applying()]) {
      const step = complete(cycle)
      expect(step.error).toBeNull()
      expect(step.next).toEqual({ phase: 'idle' })
    }
  })

  it('complete from idle is an idempotent no-op — a late timeout after natural completion is normal', () => {
    const step = complete(IDLE_CYCLE)
    expect(step.error).toBeNull()
    expect(step.next).toEqual({ phase: 'idle' })
  })

  it('IDLE_CYCLE is frozen — the shared reference can never be mutated in place', () => {
    expect(Object.isFrozen(IDLE_CYCLE)).toBe(true)
  })
})

describe('cycleIsIdle / refusalForCycle — the begin-edit gate', () => {
  it('idle is idle and yields no refusal', () => {
    expect(cycleIsIdle(IDLE_CYCLE)).toBe(true)
    expect(refusalForCycle(IDLE_CYCLE)).toBeNull()
  })

  it('non-idle phases refuse with a string NAMING the phase', () => {
    expect(cycleIsIdle(committing())).toBe(false)
    expect(refusalForCycle(committing())).toContain('committing')
    expect(cycleIsIdle(applying())).toBe(false)
    expect(refusalForCycle(applying())).toContain('applying')
  })
})

describe('Bug #1 regression (pure level) — click B while A is committing', () => {
  it('the whole commit→apply→render window refuses new begins; the queue edge is applying → idle', () => {
    // A commits: the cycle is armed BEFORE notifyEditApplied posts.
    let cycle = beginCommit(IDLE_CYCLE, EDIT_ID, 7).next
    // The old documentApplyPending latch was false here — THIS was the drop gap.
    expect(refusalForCycle(cycle)).not.toBeNull()
    // Host push validates → applying; still gated.
    cycle = beginApply(cycle, EDIT_ID, 8).next
    expect(refusalForCycle(cycle)).not.toBeNull()
    // Render completes → idle: A3's queued click for B may fire exactly now.
    cycle = complete(cycle).next
    expect(cycleIsIdle(cycle)).toBe(true)
    expect(refusalForCycle(cycle)).toBeNull()
  })
})

describe('SettleEditsResult / pendingSettleForCycle (P0.8)', () => {
  it('the union covers exactly the four plan arms (compile-time shape check)', () => {
    const results: SettleEditsResult[] = [
      { status: 'idle' },
      { status: 'cancelled' },
      { status: 'posted', editId: EDIT_ID },
      { status: 'pending', editId: EDIT_ID, phase: 'committing' },
      { status: 'pending', editId: EDIT_ID, phase: 'applying' },
    ]
    expect(results).toHaveLength(5)
  })

  it('derives pending(committing) / pending(applying) with the waitable editId', () => {
    expect(pendingSettleForCycle(committing())).toEqual({
      status: 'pending',
      editId: EDIT_ID,
      phase: 'committing',
    })
    expect(pendingSettleForCycle(applying())).toEqual({
      status: 'pending',
      editId: EDIT_ID,
      phase: 'applying',
    })
  })

  it('yields null when there is no waitable editId (idle; anonymous external apply)', () => {
    expect(pendingSettleForCycle(IDLE_CYCLE)).toBeNull()
    const external = beginApply(IDLE_CYCLE, null, 3).next
    expect(pendingSettleForCycle(external)).toBeNull()
  })
})

describe('ApplyOutcome — advisory verdict channel', () => {
  it('enumerates exactly the four host validator verdicts (compile-time check)', () => {
    const outcomes: ApplyOutcome[] = ['applied', 'rejected', 'duplicate', 'failed']
    expect(outcomes).toHaveLength(4)
  })
})
