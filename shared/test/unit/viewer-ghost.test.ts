/**
 * A2 committed-ghost lifecycle — arm, dispose, bounded restore, revision-vs-
 * advisory gating. Node runtime, structural fakes; the force-replace /
 * rejected-edit-reconvergence DOM behavior is covered in viewer-dom.test.ts.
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
    capabilities: { editing: true, export: false, webToolbar: false },
    documentRevision: 7,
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

/** Ghost-capable structural fakes: replaceWith + conversion + restore spies. */
function ghostSwapDom(
  value: string,
  mode: 'swap-element' | 'swap-children' = 'swap-element',
): {
  dom: {
    textarea: {
      value: string
      readOnly: boolean
      replaceWith(...nodes: unknown[]): void
      setAttribute(name: string, v: string): void
      classList: { add(...tokens: string[]): void }
    }
    original: unknown
    mode: 'swap-element' | 'swap-children'
    topLevelIndex: number
    focusReturn: unknown
  }
  restoredWith: unknown[]
  focusCalls: number
  removedAttrs: string[]
} {
  const restoredWith: unknown[] = []
  const removedAttrs: string[] = []
  const spies = { focusCalls: 0 }
  const original =
    mode === 'swap-children'
      ? [{ tag: 'child-a' }, { tag: 'child-b' }]
      : {
          tag: 'original-block',
          focus: () => {
            spies.focusCalls += 1
          },
          removeAttribute: (name: string) => removedAttrs.push(name),
        }
  const focusReturn =
    mode === 'swap-children'
      ? {
          tag: 'the-li',
          focus: () => {
            spies.focusCalls += 1
          },
          removeAttribute: (name: string) => removedAttrs.push(name),
        }
      : original
  return {
    dom: {
      textarea: {
        value,
        readOnly: false,
        replaceWith: (...nodes: unknown[]) => restoredWith.push(...nodes),
        setAttribute: () => {},
        classList: { add: () => {} },
      },
      original,
      mode,
      topLevelIndex: 2,
      focusReturn,
    },
    restoredWith,
    get focusCalls() {
      return spies.focusCalls
    },
    removedAttrs,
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

describe('CommittedGhost — lifecycle (A2)', () => {
  let logs: { level: string; message: string }[]
  let status: { textContent: string | null }

  beforeEach(() => {
    const stub = makeHostStub()
    logs = stub.logs
    __testing.setHost(stub.host)
    __testing.setLastRequest(validReq())
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: true, export: false, webToolbar: false },
      markdown: 'zero\none\ntwo\nthree\n',
      documentRevision: 7,
    })
    reset()
    status = { textContent: '' }
    __testing.setStatusNode(status)
  })

  afterEach(reset)

  it('a dirty commit records the full ghost model (paneIndex/editId/armedAtRevision/mode/original)', () => {
    const { dom } = ghostSwapDom('changed')
    __testing.setOpenBlockEdit(openEdit(), dom)
    settleOpenBlockEdit()
    const ghost = __testing.ghost()
    expect(ghost).toMatchObject({
      editId: 'edit-0123456789abcdef',
      paneIndex: 2,
      armedAtRevision: 7,
      mode: 'swap-element',
    })
    expect(ghost?.original).toBe(dom.original)
    // The settle invariant is about MUTABLE edits: none is open now.
    expect(__testing.activeBlockEdit()).toBeNull()
  })

  it('the bounded restore puts the ORIGINAL ELEMENT back, announces, logs, forces idle, drops the queue', async () => {
    __testing.setConvergenceTimeout(15)
    const { dom, restoredWith } = ghostSwapDom('changed')
    __testing.setOpenBlockEdit(openEdit(), dom)
    settleOpenBlockEdit()
    __testing.setQueuedOpen({
      element: { isConnected: true } as unknown as Element,
      clientX: 0,
      clientY: 0,
      expectedRevisionAtLeast: 8,
      wasTopLevel: true,
      prevTopLevelIndex: 0,
    })

    await new Promise((resolve) => setTimeout(resolve, 60))

    expect(restoredWith).toEqual([dom.original])
    expect(__testing.ghost()).toBeNull()
    expect(status.textContent).toBe(EDIT_OUTCOME_REJECTED_TEXT)
    expect(logs.some((l) => l.level === 'warn' && l.message.includes('ghost timeout'))).toBe(true)
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
    expect(__testing.queuedOpen()).toBeNull()
  })

  it('swap-children timeout restore puts the recorded CHILD LIST back (P0.1 li model)', async () => {
    __testing.setConvergenceTimeout(15)
    const { dom, restoredWith, removedAttrs } = ghostSwapDom('changed', 'swap-children')
    __testing.setOpenBlockEdit(openEdit(), dom)
    settleOpenBlockEdit()

    await new Promise((resolve) => setTimeout(resolve, 60))

    expect(restoredWith).toEqual(dom.original) // spread: each child, in order
    // P0.4: the li's transient tabindex stamp is removed on restore.
    expect(removedAttrs).toContain('tabindex')
  })

  it('disposeGhost clears the timer — a disposed ghost never restores', async () => {
    __testing.setConvergenceTimeout(15)
    const { dom, restoredWith } = ghostSwapDom('changed')
    __testing.setOpenBlockEdit(openEdit(), dom)
    settleOpenBlockEdit()
    expect(__testing.ghost()).not.toBeNull()

    __testing.disposeGhost()

    await new Promise((resolve) => setTimeout(resolve, 60))
    expect(restoredWith).toEqual([])
    expect(status.textContent).toBe('')
    expect(__testing.ghost()).toBeNull()
  })

  it('a second dirty commit disposes the previous ghost (at most one)', () => {
    const first = ghostSwapDom('changed one')
    __testing.setOpenBlockEdit(openEdit(), first.dom)
    settleOpenBlockEdit()
    const firstGhost = __testing.ghost()

    // Force the machine idle (as a completed apply would) so the second edit's
    // commit is legal, then commit another edit.
    __testing.completeCycle()
    const second = ghostSwapDom('changed two')
    __testing.setOpenBlockEdit(openEdit({ editId: 'edit-fedcba9876543210' }), second.dom)
    settleOpenBlockEdit()

    const ghost = __testing.ghost()
    expect(ghost).not.toBe(firstGhost)
    expect(ghost?.editId).toBe('edit-fedcba9876543210')
    // The superseded ghost was disposed, not restored (its pane was already stale).
    expect(first.restoredWith).toEqual([])
  })

  it('restoreGhostOnTimeout is a no-op without a ghost (idempotent with disposal)', () => {
    expect(() => __testing.restoreGhostOnTimeout()).not.toThrow()
    expect(status.textContent).toBe('')
  })

  it('notifyEditOutcome NEVER disposes the ghost — disposal rides arriving content', () => {
    const { dom, restoredWith } = ghostSwapDom('changed')
    __testing.setOpenBlockEdit(openEdit(), dom)
    settleOpenBlockEdit()

    __testing.notifyEditOutcome('edit-0123456789abcdef', 'rejected')
    __testing.notifyEditOutcome('edit-0123456789abcdef', 'applied')

    expect(__testing.ghost()).not.toBeNull()
    expect(restoredWith).toEqual([])
  })
})
