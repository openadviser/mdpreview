import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import {
  buildDocumentTextRequest,
  documentRevisionError,
  settleOpenBlockEdit,
  EDIT_SIZE_CAP_TEXT,
  __testing,
} from '../../src/bridge/viewer-entry'
import type { ActiveBlockEdit } from '../../src/edit/blockedit'
import { SIZE_CAP_LIVE_PREVIEW } from '../../src/edit/blockedit'
import type {
  EditAppliedMessage,
  HostShim,
  RenderRequest,
  RenderResult,
  ViewState,
} from '../../src/bridge/host-contract'

const VALID_TOKEN = 'render-token-0001'
const READING: ViewState = { interaction: 'reading', surface: 'rendered' }

function validResult(): RenderResult {
  return {
    html: '<p>x</p>',
    sourceHtml: '<pre>x</pre>',
    needsMermaid: false,
    mermaidTheme: 'default',
    properties: {},
    stats: { renderMs: 1, bytes: 2, truncated: false, mathCount: 0, mermaidCount: 0 },
    assetRefs: [],
  }
}

function validReq(over: Partial<RenderRequest> = {}): RenderRequest {
  return {
    schemaVersion: 2,
    markdown: '# hi',
    preRendered: null,
    inputTruncated: false,
    view: { interaction: 'reading', surface: 'rendered' },
    capabilities: { editing: true, export: false, webToolbar: true },
    documentRevision: 3,
    appearance: 'light',
    flavorProfile: {
      gfm: true,
      obsidian: true,
      math: true,
      mermaid: true,
      preset: 'smart-superset',
    },
    theme: { id: 'github', customCss: '' },
    settings: { frontmatter: 'table', mathDelimiters: ['$', '$$', '\\(', '\\[', '```math'] },
    mermaidTheme: 'default',
    renderToken: VALID_TOKEN,
    assetMap: {},
    ...over,
  }
}

/** Host stub capturing what the viewer posts (no DOM / no webkit in Node). */
function makeHostStub(): { host: HostShim; errors: { stage: string; message: string }[] } {
  const errors: { stage: string; message: string }[] = []
  const host: HostShim = {
    notifyReady: () => {},
    notifyRendered: () => {},
    notifyError: (msg) => errors.push({ stage: msg.stage, message: msg.message }),
    openExternal: () => {},
    notifyModeChanged: () => {},
    notifyEditApplied: () => {},
    notifyEditBlockStarted: () => {},
    notifyEditBlockCancelled: () => {},
    requestOpenInApp: () => {},
    log: () => {},
  }
  return { host, errors }
}

describe('documentRevisionError — the shared documentRevision constraint', () => {
  it('accepts zero and positive safe integers', () => {
    expect(documentRevisionError(0)).toBeNull()
    expect(documentRevisionError(41)).toBeNull()
    expect(documentRevisionError(Number.MAX_SAFE_INTEGER)).toBeNull()
  })

  it('rejects negative, fractional, unsafe, and non-number revisions', () => {
    expect(documentRevisionError(-1)).toBe('invalid documentRevision')
    expect(documentRevisionError(1.5)).toBe('invalid documentRevision')
    expect(documentRevisionError(Number.MAX_SAFE_INTEGER + 1)).toBe('invalid documentRevision')
    expect(documentRevisionError('7')).toBe('invalid documentRevision')
    expect(documentRevisionError(undefined)).toBe('invalid documentRevision')
  })
})

describe('buildDocumentTextRequest — applyDocumentText revision + view stamp (pure core)', () => {
  it('stamps the new revision, markdown AND view onto the last request', () => {
    const last = validReq()
    const view: ViewState = { interaction: 'editing', surface: 'source' }
    const next = buildDocumentTextRequest(last, '# new text', 7, view)
    expect(next.error).toBeUndefined()
    expect(next.request?.documentRevision).toBe(7)
    expect(next.request?.markdown).toBe('# new text')
    expect(next.request?.preRendered).toBeNull()
    // The host's CURRENT view rides the re-render request, so renderDocument's
    // applyView(req.view) after remount restores the surface/interaction — a stale
    // lastRequest.view can no longer win the race.
    expect(next.request?.view).toEqual(view)
    expect(next.request?.view).not.toBe(view) // defensive copy, not aliased host input
    // Untouched params carry over from the last validated request.
    expect(next.request?.renderToken).toBe(VALID_TOKEN)
    expect(next.request?.theme).toEqual(last.theme)
  })

  it('the stamped request is what subsequent messages echo: a second apply sees the first stamp', () => {
    // renderDocument stores the built request as state.lastRequest, so chaining the
    // output back in models the echo: the revision/view visible to the NEXT message is
    // the one applyDocumentText stamped.
    const first = buildDocumentTextRequest(validReq(), '# v7', 7, {
      interaction: 'editing',
      surface: 'rendered',
    })
    const second = buildDocumentTextRequest(first.request ?? null, '# v8', 8, READING)
    expect(first.request?.documentRevision).toBe(7)
    expect(first.request?.view).toEqual({ interaction: 'editing', surface: 'rendered' })
    expect(second.request?.documentRevision).toBe(8)
    expect(second.request?.view).toEqual(READING)
  })

  it('rejects an invalid documentRevision (non-negative safe integer required)', () => {
    expect(buildDocumentTextRequest(validReq(), '# x', -1, READING).error).toBe(
      'invalid documentRevision',
    )
    expect(buildDocumentTextRequest(validReq(), '# x', 1.5, READING).error).toBe(
      'invalid documentRevision',
    )
    expect(buildDocumentTextRequest(validReq(), '# x', '7' as never, READING).error).toBe(
      'invalid documentRevision',
    )
  })

  it('rejects a malformed view (same rules as validateRenderRequest)', () => {
    expect(buildDocumentTextRequest(validReq(), '# x', 1, null).error).toBe('invalid view')
    expect(buildDocumentTextRequest(validReq(), '# x', 1, 'reading').error).toBe('invalid view')
    expect(
      buildDocumentTextRequest(validReq(), '# x', 1, { interaction: 'reading' }).error,
    ).toBe('invalid view')
    expect(
      buildDocumentTextRequest(validReq(), '# x', 1, { interaction: 'bogus', surface: 'rendered' })
        .error,
    ).toBe('invalid view')
    expect(
      buildDocumentTextRequest(validReq(), '# x', 1, { interaction: 'reading', surface: 'bogus' })
        .error,
    ).toBe('invalid view')
  })

  it('rejects an editing view when the last request did not grant the editing capability', () => {
    const last = validReq({ capabilities: { editing: false, export: false, webToolbar: true } })
    expect(
      buildDocumentTextRequest(last, '# x', 1, { interaction: 'editing', surface: 'rendered' })
        .error,
    ).toBe('editing view without editing capability')
    // A reading view is always fine on the same capabilities.
    expect(buildDocumentTextRequest(last, '# x', 1, READING).error).toBeUndefined()
  })

  it('rejects a non-string markdown', () => {
    expect(buildDocumentTextRequest(validReq(), 42 as never, 1, READING).error).toBe(
      'markdown must be a string',
    )
  })

  it('rejects when there is no prior render', () => {
    expect(buildDocumentTextRequest(null, '# x', 1, READING).error).toBe('no prior render')
  })

  it('rejects a preRendered (Path B) last request', () => {
    const last = validReq({ preRendered: validResult() })
    expect(buildDocumentTextRequest(last, '# x', 1, READING).error).toBe(
      'not supported for preRendered (Path B) requests',
    )
  })
})

describe('settleOpenBlockEdit — every pane-resetting path settles FIRST', () => {
  // Node has no DOM: each path below either finishes before touching the DOM (invalid
  // input) or throws the moment it reaches `document`. Either way the settle counter
  // advancing proves settleOpenBlockEdit ran FIRST — before any pane DOM reset.
  beforeEach(() => {
    const { host } = makeHostStub()
    __testing.setHost(host)
    __testing.setLastRequest(null)
  })

  it('is callable directly and returns immediately (M0 seam; M2a implements commit-or-cancel)', () => {
    const before = __testing.settleOpenBlockEditCalls()
    settleOpenBlockEdit()
    expect(__testing.settleOpenBlockEditCalls()).toBe(before + 1)
  })

  it('renderDocument settles before touching the DOM', async () => {
    const before = __testing.settleOpenBlockEditCalls()
    await expect(__testing.renderDocument(validReq())).rejects.toThrow()
    expect(__testing.settleOpenBlockEditCalls()).toBeGreaterThan(before)
  })

  it('applyDocumentText settles before validation/re-render', () => {
    const before = __testing.settleOpenBlockEditCalls()
    __testing.applyDocumentText('# x', -1, READING) // invalid revision → no re-render, no DOM
    expect(__testing.settleOpenBlockEditCalls()).toBeGreaterThan(before)
  })

  it('setMode / applyView settles before the surface/interaction transition (O5)', () => {
    // An editing→reading transition tears down any open textarea; the settle must run
    // BEFORE applySurface touches the DOM (updateToolbarActive throws first in Node).
    const before = __testing.settleOpenBlockEditCalls()
    expect(() => __testing.setMode(READING)).toThrow()
    expect(__testing.settleOpenBlockEditCalls()).toBeGreaterThan(before)
  })

  it('the Mermaid repopulate reset settles before replacing the pane HTML (O5)', () => {
    // The H3 repopulate path resets el.innerHTML from the rendered HTML — the same
    // kind of wholesale reset that destroys an open textarea. The reset helper must
    // settle FIRST, before any assignment to the pane.
    const writes: string[] = []
    const fakePane = {
      set innerHTML(v: string) {
        writes.push(`html@settle=${__testing.settleOpenBlockEditCalls()}`)
        void v
      },
    } as unknown as HTMLElement
    const before = __testing.settleOpenBlockEditCalls()
    __testing.resetMermaidPlaceholders(fakePane)
    expect(__testing.settleOpenBlockEditCalls()).toBe(before + 1)
    // If the pane was written at all (a prior render populated state.result), the
    // settle counter had ALREADY advanced when the write happened.
    for (const w of writes) expect(w).toBe(`html@settle=${before + 1}`)
  })

  it('setAppearance settles before touching the DOM', () => {
    const before = __testing.settleOpenBlockEditCalls()
    expect(() => __testing.setAppearance('dark')).toThrow()
    expect(__testing.settleOpenBlockEditCalls()).toBeGreaterThan(before)
  })

  it('applyTheme settles before touching the DOM', () => {
    const before = __testing.settleOpenBlockEditCalls()
    expect(() => __testing.applyTheme({ id: 'github', customCss: '' })).toThrow()
    expect(__testing.settleOpenBlockEditCalls()).toBeGreaterThan(before)
  })
})

describe('applyDocumentText — validation errors are reported to the host', () => {
  it('posts an applyDocumentText-stage error for an invalid revision', () => {
    const { host, errors } = makeHostStub()
    __testing.setHost(host)
    __testing.setLastRequest(validReq())
    __testing.applyDocumentText('# x', -1, READING)
    expect(errors).toEqual([
      { stage: 'applyDocumentText', message: 'invalid documentRevision' },
    ])
  })

  it('posts an applyDocumentText-stage error for an invalid view (no re-render)', () => {
    const { host, errors } = makeHostStub()
    __testing.setHost(host)
    __testing.setLastRequest(validReq())
    __testing.applyDocumentText('# x', 1, { interaction: 'bogus', surface: 'rendered' } as never)
    expect(errors).toEqual([{ stage: 'applyDocumentText', message: 'invalid view' }])
  })

  it('posts an error for an editing view without the editing capability', () => {
    const { host, errors } = makeHostStub()
    __testing.setHost(host)
    __testing.setLastRequest(
      validReq({ capabilities: { editing: false, export: false, webToolbar: true } }),
    )
    __testing.applyDocumentText('# x', 1, { interaction: 'editing', surface: 'source' })
    expect(errors).toEqual([
      { stage: 'applyDocumentText', message: 'editing view without editing capability' },
    ])
  })

  it('posts an error when no prior render exists', () => {
    const { host, errors } = makeHostStub()
    __testing.setHost(host)
    __testing.setLastRequest(null)
    __testing.applyDocumentText('# x', 1, READING)
    expect(errors).toEqual([{ stage: 'applyDocumentText', message: 'no prior render' }])
  })
})

/* ------------------------------ M2a block edit ------------------------------ */

const EDITING_RENDERED: ViewState = { interaction: 'editing', surface: 'rendered' }

/** Host stub capturing the full edit-lifecycle traffic the viewer posts. */
function makeEditHostStub(): {
  host: HostShim
  errors: { stage: string; message: string }[]
  applied: EditAppliedMessage[]
  cancelled: number
  started: { start: number; end: number }[]
  logs: { level: string; message: string }[]
} {
  const captured = {
    errors: [] as { stage: string; message: string }[],
    applied: [] as EditAppliedMessage[],
    cancelled: 0,
    started: [] as { start: number; end: number }[],
    logs: [] as { level: string; message: string }[],
  }
  const host: HostShim = {
    notifyReady: () => {},
    notifyRendered: () => {},
    notifyError: (msg) => captured.errors.push({ stage: msg.stage, message: msg.message }),
    openExternal: () => {},
    notifyModeChanged: () => {},
    notifyEditApplied: (msg) => captured.applied.push(msg),
    notifyEditBlockStarted: (start, end) => captured.started.push({ start, end }),
    notifyEditBlockCancelled: () => {
      captured.cancelled += 1
    },
    requestOpenInApp: () => {},
    log: (level, message) => captured.logs.push({ level, message }),
  }
  return {
    host,
    errors: captured.errors,
    applied: captured.applied,
    get cancelled() {
      return captured.cancelled
    },
    started: captured.started,
    logs: captured.logs,
  }
}

function openEdit(over: Partial<ActiveBlockEdit> = {}): ActiveBlockEdit {
  return {
    editId: 'edit-0123456789abcdef',
    startLine: 2,
    endLine: 4,
    originalText: 'seed line 1\nseed line 2',
    ...over,
  }
}

/**
 * Structural textarea/original fakes — these tests run without a DOM; the glue
 * only duck-types what it touches. The ghost-conversion spies (setAttribute /
 * classList.add) record the A2 in-place conversion.
 */
function fakeSwapDom(value: string): {
  dom: {
    textarea: {
      value: string
      readOnly: boolean
      replaceWith(...nodes: unknown[]): void
      setAttribute(name: string, v: string): void
      classList: { add(...tokens: string[]): void }
    }
    original: unknown
    mode?: 'swap-element' | 'swap-children'
    topLevelIndex?: number
  }
  restoredWith: unknown[]
  attrs: Record<string, string>
  classes: string[]
} {
  const restoredWith: unknown[] = []
  const attrs: Record<string, string> = {}
  const classes: string[] = []
  const original = { tag: 'original-block' }
  return {
    dom: {
      textarea: {
        value,
        readOnly: false,
        replaceWith: (...nodes: unknown[]) => restoredWith.push(...nodes),
        setAttribute: (name: string, v: string) => {
          attrs[name] = v
        },
        classList: { add: (...tokens: string[]) => classes.push(...tokens) },
      },
      original,
      mode: 'swap-element',
      topLevelIndex: 3,
    },
    restoredWith,
    attrs,
    classes,
  }
}

/** Reset the cycle/ghost module state between tests (both persist per file). */
function resetCycleState(): void {
  __testing.disposeGhost()
  __testing.setEditCycle({ phase: 'idle' })
  __testing.setQueuedOpen(null)
}

describe('settleOpenBlockEdit — real commit-if-dirty-else-cancel (M2a/A2)', () => {
  let stub: ReturnType<typeof makeEditHostStub>

  beforeEach(() => {
    stub = makeEditHostStub()
    __testing.setHost(stub.host)
    __testing.setLastRequest(validReq())
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: true, export: false, webToolbar: false },
      markdown: 'zero\none\ntwo\nthree\n',
      documentRevision: 9,
    })
    __testing.setOpenBlockEdit(null, null)
    resetCycleState()
  })

  afterEach(resetCycleState)

  it('settle with no open edit posts nothing (and still counts the call)', () => {
    const before = __testing.settleOpenBlockEditCalls()
    settleOpenBlockEdit()
    expect(__testing.settleOpenBlockEditCalls()).toBe(before + 1)
    expect(stub.applied).toEqual([])
    expect(stub.cancelled).toBe(0)
  })

  it('settle-dirty commits: exact editApplied payload, ghost armed IN PLACE (A2), edit closed', () => {
    const edit = openEdit()
    const { dom, restoredWith, attrs, classes } = fakeSwapDom('changed text')
    __testing.setOpenBlockEdit(edit, dom)

    settleOpenBlockEdit()

    expect(stub.applied).toEqual([
      {
        type: 'editApplied',
        editId: 'edit-0123456789abcdef',
        // renderToken echoed from the last validated request; documentRevision
        // from the viewer state — the host's staleness/correlation keys.
        renderToken: VALID_TOKEN,
        documentRevision: 9,
        startLine: 2,
        endLine: 4,
        text: 'changed text',
      },
    ])
    expect(stub.cancelled).toBe(0)
    // A2: NO restore on a dirty commit — the textarea converts into the ghost.
    expect(restoredWith).toEqual([])
    expect(dom.textarea.readOnly).toBe(true)
    expect(attrs['aria-busy']).toBe('true')
    expect(classes).toContain('mdpreview-ghost')
    expect(__testing.activeBlockEdit()).toBeNull()
    const ghost = __testing.ghost()
    expect(ghost).not.toBeNull()
    expect(ghost?.editId).toBe('edit-0123456789abcdef')
    expect(ghost?.paneIndex).toBe(3)
    expect(ghost?.armedAtRevision).toBe(9)
    expect(ghost?.mode).toBe('swap-element')
    // P0.2: committing was entered BEFORE the post and carries the keys.
    expect(__testing.editCycle()).toEqual({
      phase: 'committing',
      editId: 'edit-0123456789abcdef',
      sinceRevision: 9,
    })
  })

  it('settle-clean cancels: editBlockCancelled, DOM restored, nothing applied, no ghost', () => {
    const edit = openEdit({ originalText: 'unchanged' })
    const { dom, restoredWith } = fakeSwapDom('unchanged')
    __testing.setOpenBlockEdit(edit, dom)

    settleOpenBlockEdit()

    expect(stub.applied).toEqual([])
    expect(stub.cancelled).toBe(1)
    expect(restoredWith).toEqual([dom.original])
    expect(__testing.activeBlockEdit()).toBeNull()
    expect(__testing.ghost()).toBeNull()
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })

  it('a second settle after the close is a no-op (exactly-once transitions)', () => {
    const edit = openEdit()
    const { dom } = fakeSwapDom('changed')
    __testing.setOpenBlockEdit(edit, dom)
    settleOpenBlockEdit()
    settleOpenBlockEdit()
    expect(stub.applied).toHaveLength(1)
    expect(stub.cancelled).toBe(0)
  })

  it('explicit cancel (Escape semantics — UNCHANGED) discards a DIRTY edit', () => {
    const edit = openEdit({ originalText: 'seed' })
    const { dom, restoredWith } = fakeSwapDom('user typed something else')
    __testing.setOpenBlockEdit(edit, dom)

    __testing.closeOpenBlockEdit('cancel')

    expect(stub.applied).toEqual([])
    expect(stub.cancelled).toBe(1)
    expect(restoredWith).toEqual([dom.original])
    expect(__testing.activeBlockEdit()).toBeNull()
    // Cancel never mints a ghost and never moves the machine.
    expect(__testing.ghost()).toBeNull()
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })

  it('a noop commit request routes through the cancel path (isNoopCommit)', () => {
    const edit = openEdit({ originalText: 'same' })
    const { dom } = fakeSwapDom('same')
    __testing.setOpenBlockEdit(edit, dom)

    __testing.closeOpenBlockEdit('commit')

    expect(stub.applied).toEqual([])
    expect(stub.cancelled).toBe(1)
    expect(__testing.ghost()).toBeNull()
  })

  it('swap-children cancel restores the recorded child LIST (P0.1 li model)', () => {
    const edit = openEdit({ originalText: 'seed' })
    const { dom, restoredWith } = fakeSwapDom('dirty')
    const children = [{ tag: 'text-a' }, { tag: 'sublist' }]
    dom.mode = 'swap-children'
    dom.original = children
    __testing.setOpenBlockEdit(edit, dom)

    __testing.closeOpenBlockEdit('cancel')

    // replaceWith(...children): the li gets its original children back, in order.
    expect(restoredWith).toEqual(children)
  })
})

describe('EditCycle wiring — the machine replaces the apply latch (P0.2, Bug #1)', () => {
  let stub: ReturnType<typeof makeEditHostStub>

  /** Flush the microtask/macrotask queue so the (rejected, in Node) re-render settles. */
  const flush = (): Promise<void> => new Promise((resolve) => setTimeout(resolve, 0))

  beforeEach(() => {
    stub = makeEditHostStub()
    __testing.setHost(stub.host)
    __testing.setLastRequest(validReq())
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: true, export: false, webToolbar: false },
      markdown: 'zero\none\ntwo\n',
      documentRevision: 0,
    })
    __testing.setOpenBlockEdit(null, null)
    resetCycleState()
  })

  afterEach(resetCycleState)

  it('applyDocumentText: validated push → applying (externalApply), → idle on completion', async () => {
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
    __testing.applyDocumentText('# new text', 1, EDITING_RENDERED)
    // The machine moves synchronously on VALIDATION — the re-render is in flight.
    expect(__testing.editCycle()).toEqual({
      phase: 'applying',
      editId: null,
      sinceRevision: 1,
      origin: 'externalApply',
    })
    __testing.beginBlockEdit(0, 1)
    expect(stub.errors).toEqual([
      { stage: 'beginBlockEdit', message: 'a document apply is in flight (applying)' },
    ])
    // The re-render completes (it REJECTS in Node — no DOM — which counts as
    // completion: success or error must return the machine to idle).
    await flush()
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
    // Re-enabled: the same begin now fails for a DIFFERENT reason (no pane in
    // Node), proving the cycle no longer refuses.
    __testing.beginBlockEdit(0, 1)
    expect(stub.errors[1]).toEqual({
      stage: 'beginBlockEdit',
      message: 'no editable block at [0, 1)',
    })
  })

  it('a validation failure never moves the machine (a rejected push is not an apply)', () => {
    __testing.applyDocumentText('# x', -1, READING)
    expect(stub.errors).toEqual([
      { stage: 'applyDocumentText', message: 'invalid documentRevision' },
    ])
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })

  it('click-B-while-A-dirty: the committing window gates BEFORE the push arrives (Bug #1)', async () => {
    // A commits (blur on B's mousedown) → committing SYNCHRONOUSLY.
    const edit = openEdit()
    const { dom } = fakeSwapDom('changed by A')
    __testing.setOpenBlockEdit(edit, dom)
    settleOpenBlockEdit()
    expect(__testing.editCycle()).toEqual({
      phase: 'committing',
      editId: edit.editId,
      sinceRevision: 0,
    })
    // B tries to open in the commit→apply gap that Bug #1's silent drop lived in.
    __testing.beginBlockEdit(0, 1)
    expect(stub.errors).toEqual([
      { stage: 'beginBlockEdit', message: 'an edit commit is in flight (committing)' },
    ])
    // The host's push arrives: resolved as OUR commit's round-trip (origin
    // 'blockEdit', keys carried over) — applyDocumentText carries no editId on
    // the wire; the single-mutable-edit invariant makes the resolution sound.
    __testing.applyDocumentText('# converged', 1, EDITING_RENDERED)
    expect(__testing.editCycle()).toEqual({
      phase: 'applying',
      editId: edit.editId,
      sinceRevision: 0,
      origin: 'blockEdit',
    })
    await flush()
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })

  it('a commit landing while APPLYING still posts, and the protocol violation is logged', () => {
    // Belt-and-suspenders: the begin gate makes this unreachable, but if an edit
    // somehow commits mid-apply it must be surfaced, not silently dropped — the
    // machine keeps its state (illegal beginCommit) and logs.
    const edit = openEdit()
    const { dom } = fakeSwapDom('changed during apply')
    __testing.setOpenBlockEdit(edit, dom)
    __testing.setEditCycle({
      phase: 'applying',
      editId: null,
      sinceRevision: 5,
      origin: 'externalApply',
    })

    settleOpenBlockEdit()

    expect(stub.applied).toHaveLength(1)
    expect(stub.applied[0].text).toBe('changed during apply')
    expect(
      stub.logs.some(
        (l) => l.level === 'error' && l.message.includes('beginCommit while applying'),
      ),
    ).toBe(true)
    // The machine did NOT jump (protocol violation keeps prior state).
    expect(__testing.editCycle()).toMatchObject({ phase: 'applying' })
  })

  it('a clean settle during a busy cycle cancels without touching the machine', () => {
    const edit = openEdit({ originalText: 'unchanged' })
    const { dom } = fakeSwapDom('unchanged')
    __testing.setOpenBlockEdit(edit, dom)
    __testing.setEditCycle({
      phase: 'applying',
      editId: null,
      sinceRevision: 5,
      origin: 'externalApply',
    })

    settleOpenBlockEdit()

    expect(stub.applied).toEqual([])
    expect(stub.cancelled).toBe(1)
    expect(stub.logs).toEqual([])
    expect(__testing.editCycle()).toMatchObject({ phase: 'applying' })
  })
})

describe('beginBlockEdit — host-driven entry, refusals reported headlessly', () => {
  let stub: ReturnType<typeof makeEditHostStub>

  beforeEach(() => {
    stub = makeEditHostStub()
    __testing.setHost(stub.host)
    __testing.setLastRequest(validReq())
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: true, export: false, webToolbar: false },
      markdown: 'zero\none\ntwo\n',
      documentRevision: 0,
    })
    __testing.setOpenBlockEdit(null, null)
  })

  it('rejects a malformed range before anything else', () => {
    __testing.beginBlockEdit(0.5, 2)
    __testing.beginBlockEdit(-1, 2)
    __testing.beginBlockEdit(3, 3)
    expect(stub.errors).toEqual([
      { stage: 'beginBlockEdit', message: 'line range must be safe integers' },
      { stage: 'beginBlockEdit', message: 'startLine must be >= 0' },
      { stage: 'beginBlockEdit', message: 'endLine must be greater than startLine' },
    ])
  })

  it('rejects while another edit is open (single active edit)', () => {
    __testing.setOpenBlockEdit(openEdit(), fakeSwapDom('x').dom)
    __testing.beginBlockEdit(0, 1)
    expect(stub.errors).toEqual([
      { stage: 'beginBlockEdit', message: 'a block edit is already open' },
    ])
  })

  it('rejects outside editing+rendered and without the editing capability', () => {
    __testing.setEditFixture({ view: READING })
    __testing.beginBlockEdit(0, 1)
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: false, export: false, webToolbar: true },
    })
    __testing.beginBlockEdit(0, 1)
    expect(stub.errors).toEqual([
      {
        stage: 'beginBlockEdit',
        message: 'block editing requires the editing interaction on the rendered surface',
      },
      { stage: 'beginBlockEdit', message: 'editing capability not granted' },
    ])
  })

  it('rejects above the live-preview size cap', () => {
    __testing.setEditFixture({ markdown: 'a'.repeat(SIZE_CAP_LIVE_PREVIEW + 1) })
    __testing.beginBlockEdit(0, 1)
    expect(stub.errors).toEqual([
      { stage: 'beginBlockEdit', message: 'document exceeds the live-preview size cap' },
    ])
  })

  describe('size-cap refusal is announced on the role="status" channel', () => {
    let status: { textContent: string | null }

    beforeEach(() => {
      status = { textContent: '' }
      __testing.setStatusNode(status)
    })
    afterEach(() => __testing.setStatusNode(null))

    it('announces when the document exceeds the cap', () => {
      __testing.setEditFixture({ markdown: 'a'.repeat(SIZE_CAP_LIVE_PREVIEW + 1) })
      __testing.beginBlockEdit(0, 1)
      expect(status.textContent).toBe(EDIT_SIZE_CAP_TEXT)
    })

    it('points to Source without promising that Source is editable', () => {
      // Above the native raw-editor cap (4 MiB) Source opens read-only, and the
      // viewer cannot see that cap, so the wording must hold in both cases.
      expect(EDIT_SIZE_CAP_TEXT).toBe(
        'This document is too large to edit blocks in place. Switch to Source to work with the text.',
      )
      expect(EDIT_SIZE_CAP_TEXT).not.toMatch(/to edit it/i)
    })

    it('stays silent at exactly the cap and for every other refusal', () => {
      __testing.setEditFixture({ markdown: 'a'.repeat(SIZE_CAP_LIVE_PREVIEW) })
      __testing.beginBlockEdit(0, 2) // under the cap: refused only for the missing block
      __testing.setEditFixture({ view: READING, markdown: 'a'.repeat(SIZE_CAP_LIVE_PREVIEW + 1) })
      __testing.beginBlockEdit(0, 1) // view refusal outranks the size cap
      expect(stub.errors.map((e) => e.message)).toEqual([
        'no editable block at [0, 2)',
        'block editing requires the editing interaction on the rendered surface',
      ])
      expect(status.textContent).toBe('')
    })
  })

  it('rejects when no rendered block carries that exact range (no pane in Node)', () => {
    __testing.beginBlockEdit(0, 2)
    expect(stub.errors).toEqual([
      { stage: 'beginBlockEdit', message: 'no editable block at [0, 2)' },
    ])
    expect(stub.started).toEqual([])
    expect(__testing.activeBlockEdit()).toBeNull()
  })
})
