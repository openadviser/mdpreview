import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import {
  needsKatexCss,
  stripSourceAttributes,
  exportCapabilityError,
  exportNeedsMermaidSettle,
  __testing,
} from '../../src/bridge/viewer-entry'
import type { ActiveBlockEdit } from '../../src/edit/blockedit'
import type {
  EditAppliedMessage,
  HostShim,
  RenderRequest,
  RenderResult,
} from '../../src/bridge/host-contract'

function result(over: Partial<RenderResult> = {}): RenderResult {
  return {
    html: '<p>x</p>',
    sourceHtml: '<pre>x</pre>',
    needsMermaid: false,
    mermaidTheme: 'default',
    properties: {},
    stats: { renderMs: 1, bytes: 2, truncated: false, mathCount: 0, mermaidCount: 0 },
    assetRefs: [],
    ...over,
  }
}

describe('needsKatexCss — the KaTeX stylesheet is linked iff the document has math', () => {
  it('is false for a math-free document (the common case pays nothing)', () => {
    expect(needsKatexCss(result())).toBe(false)
  })

  it('is true when stats.mathCount > 0', () => {
    expect(
      needsKatexCss(
        result({
          stats: { renderMs: 1, bytes: 2, truncated: false, mathCount: 3, mermaidCount: 0 },
        }),
      ),
    ).toBe(true)
  })

  it('is true when the HTML carries katex markup even with a zeroed count (Path B belt)', () => {
    expect(
      needsKatexCss(result({ html: '<p><span class="katex"><span class="katex-html">x</span></span></p>' })),
    ).toBe(true)
  })

  it('does not false-positive on the literal word katex in document text', () => {
    // html:false escapes raw HTML, so `class="katex"` can only come from the renderer;
    // prose mentioning katex stays escaped and must not trigger the link.
    expect(needsKatexCss(result({ html: '<p>we use katex for math</p>' }))).toBe(false)
    expect(needsKatexCss(result({ html: '<p>&lt;span class=&quot;katex&quot;&gt;</p>' }))).toBe(false)
  })
})

describe('stripSourceAttributes — export capture drops renderer-emitted data-source-*', () => {
  it('strips data-source-start/-end while keeping every other attribute', () => {
    const html = '<div class="mdpreview-preview"><p data-source-start="0" data-source-end="1" id="p1">hi</p></div>'
    expect(stripSourceAttributes(html)).toBe(
      '<div class="mdpreview-preview"><p id="p1">hi</p></div>',
    )
  })

  it('strips multiple occurrences across nested elements', () => {
    const html =
      '<ul data-source-start="2" data-source-end="5"><li data-source-start="2" data-source-end="3">a</li></ul>'
    expect(stripSourceAttributes(html)).toBe('<ul><li>a</li></ul>')
  })

  it('leaves unrelated data-* attributes and (escaped) text content untouched', () => {
    // Document text is HTML-escaped by the renderer (html:false), so a prose mention
    // of the attribute carries &quot; — never raw quotes — and must survive.
    const html = '<pre data-processed="true">data-source-start=&quot;9&quot; is escaped text</pre>'
    expect(stripSourceAttributes(html)).toBe(html)
  })

  it('is a no-op on attribute-free HTML', () => {
    const html = '<p>plain</p>'
    expect(stripSourceAttributes(html)).toBe(html)
  })
})

describe('exportCapabilityError — export is capability-gated', () => {
  it('is null only when the host granted export === true', () => {
    expect(exportCapabilityError({ editing: true, export: true, webToolbar: false })).toBeNull()
  })

  it('rejects when export is false, missing, or capabilities are absent', () => {
    expect(exportCapabilityError({ editing: false, export: false, webToolbar: true })).toBe(
      'export capability not granted',
    )
    expect(exportCapabilityError(undefined)).toBe('export capability not granted')
    expect(exportCapabilityError(null)).toBe('export capability not granted')
    // A truthy non-boolean must NOT pass the gate.
    expect(
      exportCapabilityError({ editing: false, export: 'yes', webToolbar: true } as never),
    ).toBe('export capability not granted')
  })
})

describe('exportNeedsMermaidSettle — capture waits for a Mermaid pass when needed', () => {
  it('requires a pass when diagrams exist but have not rendered (e.g. surface is source)', () => {
    expect(exportNeedsMermaidSettle(result({ needsMermaid: true }), false)).toBe(true)
  })

  it('needs nothing once Mermaid rendered for the current generation', () => {
    expect(exportNeedsMermaidSettle(result({ needsMermaid: true }), true)).toBe(false)
  })

  it('needs nothing for a Mermaid-free document or before any render', () => {
    expect(exportNeedsMermaidSettle(result(), false)).toBe(false)
    expect(exportNeedsMermaidSettle(null, false)).toBe(false)
  })
})

describe('prepareExportHTML — rejected without the export capability', () => {
  it('throws before touching anything when the host never granted export', async () => {
    // Fresh module state carries the default (all-false) capabilities.
    await expect(__testing.prepareExportHTML({})).rejects.toThrow(
      /export capability not granted/,
    )
  })
})

/* --------------- C3#4: export settles an open block edit FIRST --------------- */

const VALID_TOKEN = 'render-token-0001'

function validReq(over: Partial<RenderRequest> = {}): RenderRequest {
  return {
    schemaVersion: 2,
    markdown: 'zero\none\ntwo\nthree\n',
    preRendered: null,
    inputTruncated: false,
    view: { interaction: 'editing', surface: 'rendered' },
    capabilities: { editing: true, export: true, webToolbar: false },
    documentRevision: 5,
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

function makeExportHostStub(): {
  host: HostShim
  applied: EditAppliedMessage[]
  cancelled: number
} {
  const captured = { applied: [] as EditAppliedMessage[], cancelled: 0 }
  const host: HostShim = {
    notifyReady: () => {},
    notifyRendered: () => {},
    notifyError: () => {},
    openExternal: () => {},
    notifyModeChanged: () => {},
    notifyEditApplied: (msg) => captured.applied.push(msg),
    notifyEditBlockStarted: () => {},
    notifyEditBlockCancelled: () => {
      captured.cancelled += 1
    },
    requestOpenInApp: () => {},
    log: () => {},
  }
  return {
    host,
    applied: captured.applied,
    get cancelled() {
      return captured.cancelled
    },
  }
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
  dom: { textarea: { value: string; replaceWith(node: unknown): void }; original: unknown }
  restoredWith: unknown[]
} {
  const restoredWith: unknown[] = []
  const original = { tag: 'original-block' }
  return {
    dom: {
      textarea: { value, replaceWith: (node: unknown) => restoredWith.push(node) },
      original,
    },
    restoredWith,
  }
}

describe('prepareExportHTML — settles an open block edit FIRST (C3#4) and waits on cycle idle (A1/P0.2)', () => {
  let stub: ReturnType<typeof makeExportHostStub>

  beforeEach(() => {
    stub = makeExportHostStub()
    __testing.setHost(stub.host)
    __testing.setLastRequest(validReq())
    __testing.setEditFixture({
      view: { interaction: 'editing', surface: 'rendered' },
      capabilities: { editing: true, export: true, webToolbar: false },
      markdown: 'zero\none\ntwo\nthree\n',
      documentRevision: 5,
    })
    __testing.setOpenBlockEdit(null, null)
    __testing.setPreviewEl(null)
    // Reset the cycle/ghost machinery a previous (failed) test may have left armed.
    __testing.disposeGhost()
    __testing.completeCycle()
  })

  afterEach(() => {
    __testing.disposeGhost()
    __testing.completeCycle()
    __testing.setConvergenceTimeout(10_000)
  })

  it('a DIRTY mid-edit export commits: ghost armed, editApplied posted, capture proceeds after idle', async () => {
    const { dom, restoredWith } = fakeSwapDom('changed text')
    __testing.setOpenBlockEdit(openEdit(), dom)

    // Rejecting with 'nothing rendered' (no pane in this fixture) proves the flow
    // got PAST the settle, the capability gate and the cycle wait all the way to
    // the capture stage. The dirty commit parks the capture on cycle idle —
    // release it as the completed apply cycle would.
    const capture = __testing.prepareExportHTML({})
    capture.catch(() => {}) // parked rejection observed below
    await new Promise((resolve) => setTimeout(resolve, 0))
    __testing.completeCycle()
    await expect(capture).rejects.toThrow(/nothing rendered/)

    expect(stub.applied).toEqual([
      {
        type: 'editApplied',
        editId: 'edit-0123456789abcdef',
        renderToken: VALID_TOKEN,
        documentRevision: 5,
        startLine: 1,
        endLine: 3,
        text: 'changed text',
      },
    ])
    expect(stub.cancelled).toBe(0)
    // A2: the dirty commit converts the textarea to a ghost — no restore; the
    // export scrub (asserted below in the clone-scrub suite) keeps it out of
    // the captured HTML.
    expect(restoredWith).toEqual([])
    expect(__testing.activeBlockEdit()).toBeNull()
  })

  it('a CLEAN mid-edit export cancels: textarea gone, block restored, nothing applied', async () => {
    const { dom, restoredWith } = fakeSwapDom('one\ntwo') // unchanged from the seed
    __testing.setOpenBlockEdit(openEdit(), dom)

    await expect(__testing.prepareExportHTML({})).rejects.toThrow(/nothing rendered/)

    expect(stub.applied).toEqual([])
    expect(stub.cancelled).toBe(1)
    expect(restoredWith).toEqual([dom.original])
    expect(__testing.activeBlockEdit()).toBeNull()
  })

  it('a dirty settle WAITS for cycle idle before capturing', async () => {
    const { dom } = fakeSwapDom('changed text')
    __testing.setOpenBlockEdit(openEdit(), dom)

    let settled: 'pending' | 'rejected' = 'pending'
    const capture = __testing.prepareExportHTML({}).catch((err: Error) => {
      settled = 'rejected'
      throw err
    })
    // The commit was posted (cycle committing), so the capture must be PARKED —
    // not racing ahead to serialize pre-convergence DOM.
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(settled).toBe('pending')
    expect(__testing.cycleIdleWaiterCount()).toBe(1)
    expect(stub.applied).toHaveLength(1)

    // The apply cycle completes (`→ idle`) — the capture resumes and reaches the
    // capture stage ('nothing rendered' proves it got PAST the wait).
    __testing.completeCycle()
    await expect(capture).rejects.toThrow(/nothing rendered/)
    expect(__testing.cycleIdleWaiterCount()).toBe(0)
  })

  it('a busy cycle parks the capture even without an open edit', async () => {
    __testing.setEditCycle({
      phase: 'applying',
      editId: null,
      sinceRevision: null,
      origin: 'externalApply',
    })
    let settled: 'pending' | 'rejected' = 'pending'
    const capture = __testing.prepareExportHTML({}).catch((err: Error) => {
      settled = 'rejected'
      throw err
    })
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(settled).toBe('pending')

    __testing.completeCycle()
    await expect(capture).rejects.toThrow(/nothing rendered/)
  })

  it('a CLEAN settle captures immediately — no convergence wait', async () => {
    const { dom } = fakeSwapDom('one\ntwo') // unchanged from the seed → cancel
    __testing.setOpenBlockEdit(openEdit(), dom)

    // No commit posted and the cycle is idle: the capture must reach the capture
    // stage without anyone completing a cycle.
    await expect(__testing.prepareExportHTML({})).rejects.toThrow(/nothing rendered/)
    expect(__testing.cycleIdleWaiterCount()).toBe(0)
  })

  it('rejects with the DISTINCT timeout error when the cycle never idles', async () => {
    // A ghost-less busy cycle (external apply that wedged): the ONLY timer is
    // the capture's own bounded wait, so the DISTINCT error surfaces. (With a
    // ghost, its same-bound restore fires first and reconverges the pane — the
    // designed outcome — so the ghost path is covered in the a11y suite.)
    __testing.setConvergenceTimeout(30)
    __testing.setEditCycle({
      phase: 'applying',
      editId: null,
      sinceRevision: null,
      origin: 'externalApply',
    })

    await expect(__testing.prepareExportHTML({})).rejects.toThrow(
      /document apply did not settle before capture \(timeout\)/,
    )
    // The timed-out waiter must not linger for a later settle to resolve.
    expect(__testing.cycleIdleWaiterCount()).toBe(0)
  })

  it('settle-then-validate: even a capability refusal never leaves an open edit behind', async () => {
    // Locked ordering (C3#4): settle runs BEFORE the capability gate, so an open
    // edit cannot survive prepareExportHTML on ANY path.
    __testing.setEditFixture({
      capabilities: { editing: true, export: false, webToolbar: false },
    })
    const { dom } = fakeSwapDom('changed text')
    __testing.setOpenBlockEdit(openEdit(), dom)

    await expect(__testing.prepareExportHTML({})).rejects.toThrow(
      /export capability not granted/,
    )

    expect(stub.applied).toHaveLength(1) // dirty → committed (ghost), not dropped
    expect(__testing.activeBlockEdit()).toBeNull()
  })

  it('drops a queued block open and refuses queueing during the capture (A3)', async () => {
    const fakeElement = { isConnected: true } as unknown as Element
    __testing.setQueuedOpen({
      element: fakeElement,
      clientX: 0,
      clientY: 0,
      expectedRevisionAtLeast: 6,
      wasTopLevel: true,
      prevTopLevelIndex: 0,
    })
    await expect(__testing.prepareExportHTML({})).rejects.toThrow(/nothing rendered/)
    expect(__testing.queuedOpen()).toBeNull()
  })
})

/* ------------------- A1: export serializes a scrubbed CLONE ------------------ */

/** Structural preview-pane fake: cloneNode(true) hands back a distinct object so
 *  the test can prove the capture serialized the CLONE, never the live pane. */
function fakePane(outerHTML: string): { pane: HTMLElement; cloneCalls: number[] } {
  const cloneCalls: number[] = []
  const pane = {
    outerHTML: 'LIVE-PANE-MUST-NOT-SERIALIZE',
    cloneNode(deep: boolean) {
      cloneCalls.push(deep ? 1 : 0)
      return { outerHTML }
    },
  }
  return { pane: pane as unknown as HTMLElement, cloneCalls }
}

describe('prepareExportHTML — scrubbed clone (A1): chrome stripped, ghost never serialized', () => {
  let stub: ReturnType<typeof makeExportHostStub>

  beforeEach(() => {
    stub = makeExportHostStub()
    void stub
    __testing.setHost(stub.host)
    __testing.setLastRequest(validReq())
    __testing.setEditFixture({
      view: { interaction: 'editing', surface: 'rendered' },
      capabilities: { editing: true, export: true, webToolbar: false },
      markdown: 'zero\none\ntwo\nthree\n',
      documentRevision: 5,
    })
    __testing.setOpenBlockEdit(null, null)
    __testing.setResult(result())
    __testing.disposeGhost()
    __testing.completeCycle()
  })

  afterEach(() => {
    __testing.setPreviewEl(null)
    __testing.setResult(null)
  })

  it('serializes the CLONE (deep) and strips editing chrome + data-source-*', async () => {
    const { pane, cloneCalls } = fakePane(
      '<div class="mdpreview-preview markdown-body">' +
        '<p data-source-start="0" data-source-end="1" tabindex="-1">hi</p>' +
        '<textarea class="mdpreview-block-editor mdpreview-ghost" aria-busy="true" data-entry="mouse">draft **markdown**</textarea>' +
        '<ul data-source-start="1" data-source-end="3"><li data-source-start="1" data-source-end="2">a</li></ul>' +
        '</div>',
    )
    __testing.setPreviewEl(pane)

    const html = await __testing.prepareExportHTML({})

    expect(cloneCalls).toEqual([1]) // deep clone, exactly once
    expect(html).not.toContain('LIVE-PANE-MUST-NOT-SERIALIZE')
    // The ghost (A2) is REMOVED WHOLE — draft markdown must never leak (the
    // pre-fix inline.ts whole-value class regex missed exactly this shape).
    expect(html).not.toContain('draft **markdown**')
    expect(html).not.toContain('mdpreview-block-editor')
    // P0.4 litter is gone; content and structure survive.
    expect(html).not.toContain('tabindex="-1"')
    expect(html).not.toContain('aria-busy')
    expect(html).not.toContain('data-entry')
    expect(html).not.toContain('data-source-start')
    expect(html).toContain('<p>hi</p>')
    expect(html).toContain('<li>a</li>')
  })

  it('includeSourceAttrs keeps data-source-* but STILL strips the chrome', async () => {
    const { pane } = fakePane(
      '<div class="mdpreview-preview">' +
        '<p data-source-start="0" data-source-end="1">hi</p>' +
        '<textarea class="mdpreview-block-editor">draft</textarea>' +
        '</div>',
    )
    __testing.setPreviewEl(pane)

    const html = await __testing.prepareExportHTML({ includeSourceAttrs: true })

    expect(html).toContain('data-source-start="0"')
    expect(html).not.toContain('mdpreview-block-editor')
    expect(html).not.toContain('draft')
  })

  it('THROWS when block-editor markup survives the scrub (assert, never silent corruption)', async () => {
    // The stripper removes block-editor TEXTAREAS; a non-textarea element
    // carrying the class is a shape the viewer never emits — reaching it means
    // the scrub contract broke, and the capture must fail loudly rather than
    // ship unexpected editor chrome.
    const { pane } = fakePane(
      '<div><textarea class="x mdpreview-block-editor y">draft</textarea><p class="mdpreview-block-editor">fake</p></div>',
    )
    __testing.setPreviewEl(pane)

    await expect(__testing.prepareExportHTML({})).rejects.toThrow(/survived the export scrub/)
  })
})
