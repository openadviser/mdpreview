/**
 * P0.8 settleEdits (structured, in-flight-aware) + the advisory notifyEditOutcome
 * channel (P0.2). Node runtime, structural fakes — the DOM-backed
 * integration lives in viewer-dom.test.ts.
 */
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import {
  __testing,
  settleOpenBlockEdit,
  EDIT_OUTCOME_REJECTED_TEXT,
} from '../../src/bridge/viewer-entry'
import type { ActiveBlockEdit } from '../../src/edit/blockedit'
import type { HostShim, RenderRequest, ViewState } from '../../src/bridge/host-contract'

const VALID_TOKEN = 'render-token-0001'
const EDITING_RENDERED: ViewState = { interaction: 'editing', surface: 'rendered' }

function validReq(over: Partial<RenderRequest> = {}): RenderRequest {
  return {
    schemaVersion: 2,
    markdown: 'zero\none\ntwo\nthree\n',
    preRendered: null,
    inputTruncated: false,
    view: EDITING_RENDERED,
    capabilities: { editing: true, export: true, webToolbar: false },
    documentRevision: 4,
    appearance: 'light',
    flavorProfile: { gfm: true, obsidian: true, math: true, mermaid: true, preset: 'smart-superset' },
    theme: { id: 'github', customCss: '' },
    settings: { frontmatter: 'table', mathDelimiters: ['$', '$$', '\\(', '\\[', '```math'] },
    mermaidTheme: 'default',
    renderToken: VALID_TOKEN,
    assetMap: {},
    ...over,
  }
}

function makeHostStub(): { host: HostShim; logs: { level: string; message: string }[] } {
  const logs: { level: string; message: string }[] = []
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
    log: (level, message) => logs.push({ level, message }),
  }
  return { host, logs }
}

function openEdit(over: Partial<ActiveBlockEdit> = {}): ActiveBlockEdit {
  return {
    editId: 'edit-0123456789abcdef',
    startLine: 1,
    endLine: 3,
    originalText: 'one\ntwo',
    ...over,
  }
}

function fakeSwapDom(value: string): {
  textarea: { value: string; replaceWith(...nodes: unknown[]): void }
  original: unknown
} {
  return {
    textarea: { value, replaceWith: () => {} },
    original: { tag: 'original-block' },
  }
}

function reset(): void {
  __testing.disposeGhost()
  __testing.setEditCycle({ phase: 'idle' })
  __testing.setQueuedOpen(null)
  __testing.setOpenBlockEdit(null, null)
  __testing.setStatusNode(null)
  __testing.setConvergenceTimeout(10_000)
}

describe('settleEdits — all four statuses (P0.8)', () => {
  beforeEach(() => {
    const { host } = makeHostStub()
    __testing.setHost(host)
    __testing.setLastRequest(validReq())
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: true, export: true, webToolbar: false },
      markdown: 'zero\none\ntwo\nthree\n',
      documentRevision: 4,
    })
    reset()
  })

  afterEach(reset)

  it("'idle': nothing open, nothing in flight", async () => {
    await expect(__testing.settleEdits()).resolves.toEqual({ status: 'idle' })
  })

  it("'cancelled': an open CLEAN edit is cancelled, no post", async () => {
    __testing.setOpenBlockEdit(openEdit(), fakeSwapDom('one\ntwo'))
    await expect(__testing.settleEdits()).resolves.toEqual({ status: 'cancelled' })
    expect(__testing.activeBlockEdit()).toBeNull()
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })

  it("'posted': an open DIRTY edit commits and reports ITS editId (the save-boundary waiter key)", async () => {
    __testing.setOpenBlockEdit(openEdit(), fakeSwapDom('changed'))
    await expect(__testing.settleEdits()).resolves.toEqual({
      status: 'posted',
      editId: 'edit-0123456789abcdef',
    })
    // The settle minted the ghost + committing cycle like any dirty commit.
    expect(__testing.ghost()?.editId).toBe('edit-0123456789abcdef')
    expect(__testing.editCycle()).toMatchObject({ phase: 'committing' })
  })

  it("'pending' (committing): a commit already in flight reports the editId the caller must wait on", async () => {
    __testing.setEditCycle({ phase: 'committing', editId: 'edit-inflight-00001', sinceRevision: 4 })
    await expect(__testing.settleEdits()).resolves.toEqual({
      status: 'pending',
      editId: 'edit-inflight-00001',
      phase: 'committing',
    })
  })

  it("'pending' (applying, editId known): the round-trip's apply is still the same wait key", async () => {
    __testing.setEditCycle({
      phase: 'applying',
      editId: 'edit-inflight-00001',
      sinceRevision: 4,
      origin: 'blockEdit',
    })
    await expect(__testing.settleEdits()).resolves.toEqual({
      status: 'pending',
      editId: 'edit-inflight-00001',
      phase: 'applying',
    })
  })

  it('anonymous external apply (applying, null editId): awaits the idle edge, then re-derives', async () => {
    __testing.setEditCycle({
      phase: 'applying',
      editId: null,
      sinceRevision: null,
      origin: 'externalApply',
    })
    const settle = __testing.settleEdits()
    // Parked on the idle edge (nothing to key a 'pending' wait on).
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(__testing.cycleIdleWaiterCount()).toBe(1)
    __testing.completeCycle()
    await expect(settle).resolves.toEqual({ status: 'idle' })
  })

  it('anonymous external apply that never completes: the bound forces an answer', async () => {
    __testing.setConvergenceTimeout(20)
    __testing.setEditCycle({
      phase: 'applying',
      editId: null,
      sinceRevision: null,
      origin: 'externalApply',
    })
    // The bounded wait rejects internally (caught) and settleEdits re-derives:
    // still no waitable editId → 'idle' (the caller's save proceeds on the
    // buffer-canonical bytes — exactly the pre-P0.8 semantics for anonymous
    // renders, now bounded instead of wedged).
    await expect(__testing.settleEdits()).resolves.toEqual({ status: 'idle' })
  })
})

describe('notifyEditOutcome — ADVISORY only: status text, never state', () => {
  let status: { textContent: string | null }
  let logs: { level: string; message: string }[]

  beforeEach(() => {
    const stub = makeHostStub()
    logs = stub.logs
    __testing.setHost(stub.host)
    __testing.setLastRequest(validReq())
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: true, export: true, webToolbar: false },
      markdown: 'zero\none\ntwo\nthree\n',
      documentRevision: 4,
    })
    reset()
    status = { textContent: '' }
    __testing.setStatusNode(status)
  })

  afterEach(reset)

  it('rejected/failed write the role=status text', () => {
    __testing.notifyEditOutcome('edit-0123456789abcdef', 'rejected')
    expect(status.textContent).toBe(EDIT_OUTCOME_REJECTED_TEXT)
    status.textContent = ''
    __testing.notifyEditOutcome('edit-0123456789abcdef', 'failed')
    expect(status.textContent).toBe(EDIT_OUTCOME_REJECTED_TEXT)
  })

  it('applied/duplicate clear the text', () => {
    status.textContent = EDIT_OUTCOME_REJECTED_TEXT
    __testing.notifyEditOutcome('edit-0123456789abcdef', 'applied')
    expect(status.textContent).toBe('')
    status.textContent = EDIT_OUTCOME_REJECTED_TEXT
    __testing.notifyEditOutcome('edit-0123456789abcdef', 'duplicate')
    expect(status.textContent).toBe('')
  })

  it('NEVER gates state: ghost, cycle and queue are untouched by any outcome', () => {
    // Arm the full trio, then fire every outcome — nothing may move: disposal
    // and queue-drop gate on documentRevision (the apply push), because this
    // channel RACES that push.
    const stub2 = fakeSwapDom('changed')
    __testing.setOpenBlockEdit(openEdit(), {
      textarea: stub2.textarea,
      original: stub2.original,
      mode: 'swap-element',
      topLevelIndex: 1,
    })
    settleOpenBlockEdit()
    const ghostBefore = __testing.ghost()
    const cycleBefore = __testing.editCycle()
    const queued = {
      element: { isConnected: true } as unknown as Element,
      clientX: 0,
      clientY: 0,
      expectedRevisionAtLeast: 5,
      wasTopLevel: true,
      prevTopLevelIndex: 0,
    }
    __testing.setQueuedOpen(queued)

    for (const outcome of ['applied', 'rejected', 'duplicate', 'failed']) {
      __testing.notifyEditOutcome('edit-0123456789abcdef', outcome)
    }

    expect(__testing.ghost()).toBe(ghostBefore)
    expect(__testing.editCycle()).toEqual(cycleBefore)
    expect(__testing.queuedOpen()).toBe(queued)
  })

  it('a malformed outcome is logged and ignored (untyped bridge)', () => {
    status.textContent = 'prior'
    __testing.notifyEditOutcome('edit-0123456789abcdef', 'exploded')
    expect(status.textContent).toBe('prior')
    expect(logs.some((l) => l.level === 'warn' && l.message.includes('malformed'))).toBe(true)
  })
})
