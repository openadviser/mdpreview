// @vitest-environment happy-dom
// @vitest-environment-options { "settings": { "disableCSSFileLoading": true, "disableJavaScriptFileLoading": true, "handleDisabledFileLoadingAsSuccess": true } }
/**
 * DOM-backed integration of the v1.2 editor-polish center: A1 patch path
 * (identity preservation, keep-restamp at depth, invariant fallback), A2 ghost
 * force-replace + rejected-edit reconvergence, P0.1 li swap-children, P0.6
 * lazy-source keep/stale, B5 editing class, M3 aria-live, and the A1 export
 * clone/scrub — all driven through the REAL renderer (core/pipeline) against a
 * real (happy-dom) document, exactly like the WKWebView flow.
 */
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { renderToHTML } from '../../src/core/pipeline'
import { __testing, settleOpenBlockEdit } from '../../src/bridge/viewer-entry'
import type { HostShim, RenderRequest, ViewState } from '../../src/bridge/host-contract'

const VALID_TOKEN = 'render-token-0001'
const EDITING_RENDERED: ViewState = { interaction: 'editing', surface: 'rendered' }
const READING: ViewState = { interaction: 'reading', surface: 'rendered' }

/** Lines: 0 '# Title', 1 '', 2 'para one', 3 '', 4 '- item a', 5 '- item b'. */
const MD = '# Title\n\npara one\n\n- item a\n- item b\n'

function validReq(over: Partial<RenderRequest> = {}): RenderRequest {
  return {
    schemaVersion: 2,
    markdown: MD,
    preRendered: null,
    inputTruncated: false,
    view: EDITING_RENDERED,
    capabilities: { editing: true, export: true, webToolbar: false },
    documentRevision: 0,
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

function makeHostStub(): {
  host: HostShim
  rendered: number[]
  errors: { stage: string; message: string }[]
  logs: { level: string; message: string }[]
  applied: number
} {
  const captured = {
    rendered: [] as number[],
    errors: [] as { stage: string; message: string }[],
    logs: [] as { level: string; message: string }[],
    applied: 0,
  }
  const host: HostShim = {
    notifyReady: () => {},
    notifyRendered: (msg) => captured.rendered.push(msg.height),
    notifyError: (msg) => captured.errors.push({ stage: msg.stage, message: msg.message }),
    openExternal: () => {},
    notifyModeChanged: () => {},
    notifyEditApplied: () => {
      captured.applied += 1
    },
    notifyEditBlockStarted: () => {},
    notifyEditBlockCancelled: () => {},
    requestOpenInApp: () => {},
    log: (level, message) => captured.logs.push({ level, message }),
  }
  return {
    host,
    rendered: captured.rendered,
    errors: captured.errors,
    logs: captured.logs,
    get applied() {
      return captured.applied
    },
  }
}

const flush = (): Promise<void> => new Promise((resolve) => setTimeout(resolve, 0))

function pane(): HTMLElement {
  const el = document.querySelector('.mdpreview-preview')
  if (!el) throw new Error('preview pane not mounted')
  return el as HTMLElement
}

let stub: ReturnType<typeof makeHostStub>

beforeEach(() => {
  document.body.innerHTML =
    '<header id="mdpreview-toolbar" hidden></header>' +
    '<main id="mdpreview-root" aria-live="polite" tabindex="-1"></main>' +
    '<div id="mdpreview-status" role="status" aria-live="polite"></div>'
  globalThis.mdpreviewRenderer = { renderToHTML }
  stub = makeHostStub()
  __testing.setHost(stub.host)
  __testing.disposeGhost()
  __testing.setEditCycle({ phase: 'idle' })
  __testing.setQueuedOpen(null)
  __testing.setOpenBlockEdit(null, null)
  __testing.setStatusNode(null)
  __testing.setConvergenceTimeout(10_000)
})

afterEach(async () => {
  __testing.disposeGhost()
  __testing.setEditCycle({ phase: 'idle' })
  __testing.setQueuedOpen(null)
  await flush() // drain any pending render completions before the next test
})

describe('A1 patch path — identity, keep-restamp, handshake', () => {
  it('replaces ONLY the changed block; pane and kept nodes keep identity; rendered posts', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    const paneBefore = pane()
    const [h1Before, pBefore, ulBefore] = Array.from(paneBefore.children)
    expect(pBefore.textContent).toBe('para one')
    expect(stub.rendered).toHaveLength(1)

    __testing.applyDocumentText(MD.replace('para one', 'para CHANGED'), 1, EDITING_RENDERED)
    await flush()

    // The pane node itself and the untouched blocks are the SAME live nodes.
    expect(pane()).toBe(paneBefore)
    expect(paneBefore.children[0]).toBe(h1Before)
    expect(paneBefore.children[2]).toBe(ulBefore)
    // Only the paragraph was swapped.
    expect(paneBefore.children[1]).not.toBe(pBefore)
    expect(paneBefore.children[1].textContent).toBe('para CHANGED')
    // Swift contract: EVERY applyDocumentText re-render posts a rendered handshake.
    expect(stub.rendered).toHaveLength(2)
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })

  it('keep ops re-stamp data-source-* AT ALL DEPTHS when line numbers shift', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    const ulBefore = pane().children[2]
    expect(ulBefore.getAttribute('data-source-start')).toBe('4')

    // 'para one' → two lines: everything below shifts down by one.
    __testing.applyDocumentText('# Title\n\npara\nCHANGED\n\n- item a\n- item b\n', 1, EDITING_RENDERED)
    await flush()

    const ul = pane().children[2]
    expect(ul).toBe(ulBefore) // kept, not replaced
    expect(ul.getAttribute('data-source-start')).toBe('5')
    expect(ul.getAttribute('data-source-end')).toBe('7')
    const items = ul.querySelectorAll('li')
    expect(items[0].getAttribute('data-source-start')).toBe('5')
    expect(items[0].getAttribute('data-source-end')).toBe('6')
    expect(items[1].getAttribute('data-source-start')).toBe('6')
    expect(items[1].getAttribute('data-source-end')).toBe('7')
  })

  it('post-patch invariant failure falls back to a full remount (logged, content correct)', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    const paneBefore = pane()
    // Sabotage a nested mapped attr so the live sequence can no longer match.
    pane().querySelectorAll('li')[1].removeAttribute('data-source-start')

    __testing.applyDocumentText(MD.replace('para one', 'para CHANGED'), 1, EDITING_RENDERED)
    await flush()

    expect(
      stub.logs.some((l) => l.level === 'error' && l.message.includes('post-patch invariant')),
    ).toBe(true)
    // Remount: fresh pane node, correct content, attrs restored.
    expect(pane()).not.toBe(paneBefore)
    expect(pane().children[1].textContent).toBe('para CHANGED')
    expect(pane().querySelectorAll('li')[1].getAttribute('data-source-start')).toBe('5')
    expect(stub.rendered).toHaveLength(2)
  })
})

describe('block editor line endings', () => {
  it('settles an untouched mixed-ending paragraph without posting a change', async () => {
    await __testing.renderDocument(validReq({ markdown: 'one\r\ntwo\nthree\r\n' }))
    await flush()
    __testing.beginBlockEdit(0, 3)
    const textarea = pane().querySelector('textarea')!
    // WKWebView exposes LF in .value even if the original seed contained CRLF.
    textarea.value = 'one\ntwo\nthree'
    settleOpenBlockEdit()
    expect(stub.applied).toBe(0)
    expect(pane().querySelector('textarea')).toBeNull()
  })

  it('refuses ambiguous block ranges until lone CRs are removed in Source', async () => {
    await __testing.renderDocument(validReq({ markdown: '# A\r# B\n\n# C' }))
    await flush()
    __testing.beginBlockEdit(0, 1)
    expect(pane().querySelector('textarea')).toBeNull()
    expect(document.getElementById('mdpreview-status')?.textContent).toContain('Source')
    __testing.applyDocumentText('# A\r\n# B\n\n# C', 1, EDITING_RENDERED)
    await flush()
    __testing.beginBlockEdit(0, 1)
    expect(pane().querySelector('textarea')?.value).toBe('# A')
    settleOpenBlockEdit()
  })
})

describe('A2 ghost — commit converts in place, arriving content reconverges', () => {
  it('dirty commit: textarea → ghost; the apply force-replaces it with the real block', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    __testing.beginBlockEdit(2, 3) // the paragraph
    const textarea = pane().querySelector('textarea.mdpreview-block-editor') as HTMLTextAreaElement
    expect(textarea).not.toBeNull()
    expect(textarea.getAttribute('data-entry')).toBe('keyboard') // host path = keyboard (B1)
    textarea.value = 'para EDITED'

    settleOpenBlockEdit()

    // In-place conversion (A2): same node, now inert + marked.
    expect(pane().children[1]).toBe(textarea)
    expect(textarea.readOnly).toBe(true)
    expect(textarea.getAttribute('aria-busy')).toBe('true')
    expect(textarea.classList.contains('mdpreview-ghost')).toBe(true)
    expect(stub.applied).toBe(1)
    expect(__testing.ghost()?.paneIndex).toBe(1)

    __testing.applyDocumentText(MD.replace('para one', 'para EDITED'), 1, EDITING_RENDERED)
    await flush()

    expect(__testing.ghost()).toBeNull()
    expect(pane().querySelector('textarea')).toBeNull()
    expect(pane().children[1].textContent).toBe('para EDITED')
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })

  it('rejected-edit reconvergence: a SAME-revision re-push of identical content still replaces the ghost', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    __testing.beginBlockEdit(2, 3)
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = 'para REJECTED'
    settleOpenBlockEdit()
    expect(__testing.ghost()).not.toBeNull()

    // The host rejected: it re-pushes the CURRENT document — same revision,
    // same content. prev/next blocks compare EQUAL, so only the A2
    // force-replace can clear the ghost (the exact case it exists for).
    __testing.applyDocumentText(MD, 0, EDITING_RENDERED)
    await flush()

    expect(__testing.ghost()).toBeNull()
    expect(pane().querySelector('textarea')).toBeNull()
    expect(pane().children[1].textContent).toBe('para one')
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })
})

describe('P0.1 li swap-children — item-level editing keeps list semantics', () => {
  it('beginBlockEdit resolves the DEEPEST range match (F4) and swaps the li CHILDREN', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    const li = pane().querySelectorAll('li')[0]
    expect(li.getAttribute('data-source-start')).toBe('4')

    __testing.beginBlockEdit(4, 5)

    // The <li> stays in the tree (marker stays visible); the textarea is its sole child.
    expect(li.isConnected).toBe(true)
    expect(li.children).toHaveLength(1)
    const textarea = li.children[0] as HTMLTextAreaElement
    expect(textarea.tagName.toLowerCase()).toBe('textarea')
    expect(textarea.value).toBe('- item a')
    expect(li.getAttribute('tabindex')).toBe('-1') // focus-return stamp

    __testing.closeOpenBlockEdit('cancel')

    // Cancel restores the recorded child list and removes the stamp (P0.4).
    expect(li.querySelector('textarea')).toBeNull()
    expect(li.textContent).toBe('item a')
    expect(li.hasAttribute('tabindex')).toBe(false)
  })
})

describe('B5/M3 — editing affordance class + aria-live scoping', () => {
  it('html.mdpreview-editing tracks editing+rendered only', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    expect(document.documentElement.classList.contains('mdpreview-editing')).toBe(true)
    __testing.setMode(READING)
    expect(document.documentElement.classList.contains('mdpreview-editing')).toBe(false)
    __testing.setMode(EDITING_RENDERED)
    expect(document.documentElement.classList.contains('mdpreview-editing')).toBe(true)
    __testing.setMode({ interaction: 'editing', surface: 'source' })
    expect(document.documentElement.classList.contains('mdpreview-editing')).toBe(false)
  })

  it('the root is aria-live=off while the apply cycle is busy, polite again after (reading mode)', async () => {
    await __testing.renderDocument(validReq({ view: READING }))
    await flush()
    const root = document.getElementById('mdpreview-root') as HTMLElement
    expect(root.getAttribute('aria-live')).toBe('polite')

    __testing.applyDocumentText(MD.replace('para one', 'para CHANGED'), 1, READING)
    expect(root.getAttribute('aria-live')).toBe('off') // stamped synchronously on beginApply
    await flush()
    expect(root.getAttribute('aria-live')).toBe('polite')
  })

  it('notifyEditOutcome writes the real #mdpreview-status live region', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    __testing.notifyEditOutcome('edit-0123456789abcdef', 'rejected')
    expect(document.getElementById('mdpreview-status')?.textContent).toContain(
      'could not be applied',
    )
    __testing.notifyEditOutcome('edit-0123456789abcdef', 'applied')
    expect(document.getElementById('mdpreview-status')?.textContent).toBe('')
  })
})

describe('P0.6 lazy sourceHtml — keep on empty, refresh on user-driven switch', () => {
  it('an apply with the source pane hidden keeps the OLD source DOM and marks stale; setMode(source) refreshes', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    const sourceEl = document.querySelector('.mdpreview-source') as HTMLElement
    expect(sourceEl.innerHTML).toContain('para one')

    __testing.applyDocumentText(MD.replace('para one', 'para CHANGED'), 1, EDITING_RENDERED)
    await flush()

    // The hidden pane was NOT re-rendered (P0.6) and NOT blanked: stale, kept.
    expect(document.querySelector('.mdpreview-source')).toBe(sourceEl)
    expect(sourceEl.innerHTML).toContain('para one')
    expect(sourceEl.innerHTML).not.toContain('para CHANGED')
    expect(__testing.sourcePaneStale()).toBe(true)

    // Host-driven switch to source (outside any render stack) re-renders it.
    __testing.setMode({ interaction: 'editing', surface: 'source' })
    expect(sourceEl.innerHTML).toContain('para CHANGED')
    expect(__testing.sourcePaneStale()).toBe(false)
  })

  it('an apply while the SOURCE surface is visible renders source in the same pass', async () => {
    await __testing.renderDocument(validReq({ view: { interaction: 'editing', surface: 'source' } }))
    await flush()
    const sourceEl = document.querySelector('.mdpreview-source') as HTMLElement

    __testing.applyDocumentText(
      MD.replace('para one', 'para CHANGED'),
      1,
      { interaction: 'editing', surface: 'source' },
    )
    await flush()

    expect(sourceEl.innerHTML).toContain('para CHANGED')
    expect(__testing.sourcePaneStale()).toBe(false)
  })
})

describe('A1 export — scrubbed clone from the real pane', () => {
  it('a still-pending ghost is never serialized; the live pane is untouched by the capture', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    __testing.beginBlockEdit(2, 3)
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = 'draft SECRET markdown'
    settleOpenBlockEdit() // → ghost + committing

    const capture = __testing.prepareExportHTML({})
    capture.catch(() => {})
    await flush()
    // Force the idle edge WITHOUT an apply (the wedged-host case the ghost
    // bound covers): the ghost is still in the pane at capture time — the
    // scrub must drop it whole (pending draft text NEVER leaks; the pending
    // block is simply absent until reconvergence).
    __testing.completeCycle()
    const html = await capture

    expect(html).not.toContain('SECRET')
    expect(html).not.toContain('textarea')
    expect(html).not.toContain('mdpreview-block-editor')
    expect(html).not.toContain('data-source-start')
    expect(html).toContain('item a') // the rest of the document survives
    // The scrub ran on a CLONE: the live ghost is still in the pane.
    expect(pane().querySelector('textarea.mdpreview-ghost')).not.toBeNull()
  })

  it('after reconvergence the export carries the committed content', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    __testing.beginBlockEdit(2, 3)
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = 'para EDITED'
    settleOpenBlockEdit()

    const capture = __testing.prepareExportHTML({})
    capture.catch(() => {})
    await flush()
    // The REAL apply lands while the capture is parked on cycle idle.
    __testing.applyDocumentText(MD.replace('para one', 'para EDITED'), 1, EDITING_RENDERED)
    await flush()
    const html = await capture

    expect(html).toContain('para EDITED')
    expect(html).not.toContain('textarea')
    expect(html).not.toContain('data-source-start')
    expect(pane().querySelector('textarea')).toBeNull()
  })
})

describe('C1 fallback coherence — a failed render leaves NO pointer into the dead pane', () => {
  it('after a fallback, prepareExportHTML rejects with nothing-rendered (never the stale detached pane)', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    expect(pane().textContent).toContain('para one')

    // Runtime schema guard → plaintext fallback (R4): the old pane is DETACHED.
    await __testing.renderDocument(validReq({ schemaVersion: 999 }))

    expect(stub.errors.at(-1)?.stage).toBe('schema')
    expect(document.querySelector('pre.mdpreview-fallback')).not.toBeNull()
    expect(document.querySelector('.mdpreview-preview')).toBeNull()
    // The C1 fix: previewEl was nulled with the pane, so the capture fails its
    // existing gate instead of serializing detached DOM.
    await expect(__testing.prepareExportHTML({})).rejects.toThrow(
      'prepareExportHTML: nothing rendered',
    )
  })

  it('fallback disposes an armed ghost (timer cleared, no late restore) and drops the queued open', async () => {
    __testing.setConvergenceTimeout(20)
    await __testing.renderDocument(validReq())
    await flush()
    __testing.beginBlockEdit(2, 3)
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = 'para DIRTY'
    settleOpenBlockEdit() // dirty commit → ghost armed (20ms restore bound)
    expect(__testing.ghost()).not.toBeNull()
    __testing.setQueuedOpen({
      element: pane().children[0],
      clientX: 0,
      clientY: 0,
      expectedRevisionAtLeast: 1,
      wasTopLevel: true,
      prevTopLevelIndex: 0,
    })

    await __testing.renderDocument(validReq({ schemaVersion: 999 }))

    expect(__testing.ghost()).toBeNull()
    expect(__testing.queuedOpen()).toBeNull()
    // Timer CLEARED, not merely orphaned: wait past the shortened bound — a
    // surviving timer would fire the ghost-timeout restore (warn log + status
    // announcement) against a node that no longer exists.
    await new Promise((resolve) => setTimeout(resolve, 60))
    expect(stub.logs.some((l) => l.message.includes('ghost timeout'))).toBe(false)
    expect(document.getElementById('mdpreview-status')?.textContent).toBe('')
  })

  it('an apply whose render throws still completes the cycle and posts the handshake', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    globalThis.mdpreviewRenderer = {
      renderToHTML: () => {
        throw new Error('renderer exploded')
      },
    }

    __testing.applyDocumentText(MD.replace('para one', 'boom'), 1, EDITING_RENDERED)
    await flush()

    expect(stub.errors.at(-1)?.stage).toBe('render')
    expect(stub.rendered).toHaveLength(2) // the fallback still posts rendered (R4)
    // Fallback is a render COMPLETION path: applyDocumentText's done() wiring
    // must still reach `→ idle` (editing never wedges shut).
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
    await expect(__testing.prepareExportHTML({})).rejects.toThrow(
      'prepareExportHTML: nothing rendered',
    )
  })

  it('a subsequent valid render recovers fully: pane remounts and export works again', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    await __testing.renderDocument(validReq({ schemaVersion: 999 }))
    await expect(__testing.prepareExportHTML({})).rejects.toThrow(
      'prepareExportHTML: nothing rendered',
    )

    await __testing.renderDocument(validReq())
    await flush()

    expect(document.querySelector('pre.mdpreview-fallback')).toBeNull()
    expect(pane().textContent).toContain('para one')
    const html = await __testing.prepareExportHTML({})
    expect(html).toContain('para one')
    expect(html).not.toContain('data-source-start')
  })
})

describe('Revision-less repaints keep the committed ghost visible', () => {
  /** Lines: 0 '# Title', 1 '', 2 'para one', 3 '', 4-6 mermaid fence. Pane: h1, p, pre.mermaid. */
  const MERMAID_MD = '# Title\n\npara one\n\n```mermaid\ngraph TD; A-->B;\n```\n'

  it('setAppearance mid commit→apply re-seats the ghost (no pre-edit flash); the apply still reconverges', async () => {
    await __testing.renderDocument(validReq({ markdown: MERMAID_MD }))
    await flush()
    __testing.beginBlockEdit(2, 3) // the paragraph, paneIndex 1
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = 'para EDITED'
    settleOpenBlockEdit() // dirty commit → ghost armed, committing

    __testing.setAppearance('dark') // re-theme reset repaints from the CACHED (pre-edit) html

    // Plan A2 gate: no newer revision arrived, so the ghost survives — the SAME
    // node is back at its pane index (the user keeps seeing their committed
    // text), record still armed for the pending apply.
    expect(__testing.ghost()).not.toBeNull()
    expect(pane().children[1]).toBe(textarea)
    expect((pane().children[1] as HTMLTextAreaElement).value).toBe('para EDITED')
    expect(pane().children[1].classList.contains('mdpreview-ghost')).toBe(true)

    __testing.applyDocumentText(MERMAID_MD.replace('para one', 'para EDITED'), 1, EDITING_RENDERED)
    await flush()

    // Arriving content (newer revision) retires the ghost as before.
    expect(__testing.ghost()).toBeNull()
    expect(pane().querySelector('textarea')).toBeNull()
    expect(pane().children[1].textContent).toBe('para EDITED')
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
  })

  it('the mermaid wholesale repopulate likewise re-seats the ghost', async () => {
    await __testing.renderDocument(validReq({ markdown: MERMAID_MD }))
    await flush()
    __testing.beginBlockEdit(2, 3)
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = 'para EDITED'
    settleOpenBlockEdit()

    __testing.resetMermaidPlaceholders(pane()) // remount-mode (wholesale) arm

    expect(__testing.ghost()).not.toBeNull()
    expect(pane().children[1]).toBe(textarea)
    expect((pane().children[1] as HTMLTextAreaElement).value).toBe('para EDITED')
  })

  it('a swap-children ghost cannot be re-seated at top level (P0.1) — disposes with a warn, never crashes', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    __testing.beginBlockEdit(4, 5) // li item → swap-children ghost
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = '- item EDITED'
    settleOpenBlockEdit()
    expect(__testing.ghost()).not.toBeNull()

    __testing.resetMermaidPlaceholders(pane())

    expect(__testing.ghost()).toBeNull() // documented fallback: dispose + warn
    expect(stub.logs.some((l) => l.level === 'warn' && l.message.includes('ghost re-seat failed'))).toBe(true)
    expect(pane().querySelector('textarea')).toBeNull() // node died with the repaint
  })

  it('the dispose-fallback arms an orphaned-commit watchdog — a wedged apply still announces + idles the cycle', async () => {
    __testing.setConvergenceTimeout(20)
    await __testing.renderDocument(validReq())
    await flush()
    __testing.beginBlockEdit(4, 5) // li item → swap-children ghost (re-seat impossible)
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = '- item EDITED'
    settleOpenBlockEdit()

    __testing.resetMermaidPlaceholders(pane()) // dispose-fallback path (no newer content)
    expect(__testing.ghost()).toBeNull()

    // The apply NEVER arrives (wedged host). Past the bound, the watchdog keeps
    // the user-facing half of the restore net: announcement + warn + cycle idle.
    await new Promise((resolve) => setTimeout(resolve, 60))
    expect(document.getElementById('mdpreview-status')?.textContent).not.toBe('')
    expect(
      stub.logs.some((l) => l.level === 'warn' && l.message.includes('orphaned-commit watchdog')),
    ).toBe(true)
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
    __testing.setConvergenceTimeout(10_000)
  })

  it('the watchdog no-ops when the apply reconverged normally', async () => {
    __testing.setConvergenceTimeout(20)
    await __testing.renderDocument(validReq())
    await flush()
    __testing.beginBlockEdit(4, 5)
    const textarea = pane().querySelector('textarea') as HTMLTextAreaElement
    textarea.value = '- item EDITED'
    settleOpenBlockEdit()
    __testing.resetMermaidPlaceholders(pane()) // arms the watchdog

    // Reconverge with newer content BEFORE the bound: revision gate defuses it.
    __testing.applyDocumentText(MD.replace('- item a', '- item EDITED'), 1, EDITING_RENDERED)
    await flush()
    await new Promise((resolve) => setTimeout(resolve, 60))
    expect(
      stub.logs.some((l) => l.level === 'warn' && l.message.includes('orphaned-commit watchdog')),
    ).toBe(false)
    __testing.setConvergenceTimeout(10_000)
  })
})

describe('A fallen-back render reports failure, not success', () => {
  it('renderDocument resolves true for a real render, false for a fallback', async () => {
    await expect(__testing.renderDocument(validReq())).resolves.toBe(true)
    await flush()
    await expect(__testing.renderDocument(validReq({ schemaVersion: 999 }))).resolves.toBe(false)
  })

  it('a fallen-back APPLY drops the queued open on the failure path and still completes the cycle', async () => {
    await __testing.renderDocument(validReq())
    await flush()
    __testing.setQueuedOpen({
      element: pane().children[1],
      clientX: 0,
      clientY: 0,
      expectedRevisionAtLeast: 1,
      wasTopLevel: true,
      prevTopLevelIndex: 1,
    })
    globalThis.mdpreviewRenderer = {
      renderToHTML: () => {
        throw new Error('renderer exploded')
      },
    }

    __testing.applyDocumentText(MD.replace('para one', 'boom'), 1, EDITING_RENDERED)
    await flush()

    // done(false) route: the queue is dropped (null revision — the promised
    // content never mounted), never fired, and the cycle still reaches idle.
    expect(__testing.queuedOpen()).toBeNull()
    expect(__testing.activeBlockEdit()).toBeNull()
    expect(__testing.editCycle()).toEqual({ phase: 'idle' })
    expect(stub.logs.some((l) => l.message.includes('queued block open dropped'))).toBe(true)
  })
})

describe('Keep-op resync never stomps user-toggled live state', () => {
  /** Lines: 0 '# Title', 1 '', 2 'para one', 3 '', 4 '- [ ] task a', 5 '- [x] task b'. */
  const TASK_MD = '# Title\n\npara one\n\n- [ ] task a\n- [x] task b\n'

  it('a user-toggled checkbox survives an UNRELATED-block patch (the list is a keep op)', async () => {
    await __testing.renderDocument(validReq({ markdown: TASK_MD }))
    await flush()
    const box = pane().querySelector('input[type="checkbox"]') as HTMLInputElement
    expect(box.checked).toBe(false)
    box.checked = true // the user's optimistic toggle (B6 preview)

    __testing.applyDocumentText(TASK_MD.replace('para one', 'para CHANGED'), 1, EDITING_RENDERED)
    await flush()

    expect(pane().children[1].textContent).toBe('para CHANGED')
    expect(pane().querySelector('input[type="checkbox"]')).toBe(box) // kept node identity
    expect(box.checked).toBe(true) // live state survived the keep-resync
  })

  it('resyncKeptBlock restamps data-source-* and strips tabindex, but leaves details.open alone', () => {
    // The renderer (html:false) cannot emit <details> today, so the contract is
    // proven at the unit seam: a keep must never force live open/checked state
    // back to the template attributes.
    const liveWrap = document.createElement('div')
    liveWrap.innerHTML =
      '<details data-source-start="0" data-source-end="2" tabindex="-1"><summary>s</summary>x</details>'
    const live = liveWrap.firstElementChild as HTMLDetailsElement
    live.open = true // user expanded
    const tplWrap = document.createElement('div')
    tplWrap.innerHTML =
      '<details data-source-start="3" data-source-end="5"><summary>s</summary>x</details>'

    __testing.resyncKeptBlock(live, tplWrap.firstElementChild as Element)

    expect(live.open).toBe(true) // NOT stomped back to the template's closed state
    expect(live.getAttribute('data-source-start')).toBe('3')
    expect(live.getAttribute('data-source-end')).toBe('5')
    expect(live.hasAttribute('tabindex')).toBe(false)
  })
})

describe('appex toolbar — Open-in-app hand-off button', () => {
  it('labels the button with the product name for the read-only appex capability set', async () => {
    await __testing.renderDocument(
      validReq({ view: READING, capabilities: { editing: false, export: false, webToolbar: true } }),
    )
    await flush()

    const btn = document.getElementById('mdpreview-open-in-app')
    expect(btn).not.toBeNull()
    expect(btn?.textContent).toBe('Open in MD Preview')
    expect(document.getElementById('mdpreview-toolbar')?.hasAttribute('hidden')).toBe(false)
  })
})
