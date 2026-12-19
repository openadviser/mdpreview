/**
 * B1/B5 edit-open UX decisions + A1 patch eligibility/invariant compare +
 * P0.6 lazy-source stale rules — the viewer's exported pure helpers and the
 * refreshSourcePaneIfStale glue (structural fakes; no DOM).
 */
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import {
  __testing,
  blockEditKeyAction,
  indentEdit,
  outdentEdit,
  blockEditSpellcheck,
  linkClickAction,
  patchEligibility,
  sourceRangeSequencesEqual,
} from '../../src/bridge/viewer-entry'
import type {
  HostShim,
  RenderRequest,
  RenderResult,
  ViewState,
} from '../../src/bridge/host-contract'

const EDITING_RENDERED: ViewState = { interaction: 'editing', surface: 'rendered' }
const READING: ViewState = { interaction: 'reading', surface: 'rendered' }

describe('blockEditKeyAction — keydown routing incl. IME guards (B5)', () => {
  it('Escape cancels; ⌘Enter commits (unchanged shipped semantics)', () => {
    expect(blockEditKeyAction('Escape', false, false, false)).toBe('cancel')
    expect(blockEditKeyAction('Enter', true, false, false)).toBe('commit')
    expect(blockEditKeyAction('Enter', false, false, false)).toBe('none')
  })

  it('Tab indents; Shift+Tab outdents', () => {
    expect(blockEditKeyAction('Tab', false, false, false)).toBe('indent')
    expect(blockEditKeyAction('Tab', false, true, false)).toBe('outdent')
  })

  it('IME guard: EVERYTHING is ignored while composing (keys belong to the IME)', () => {
    expect(blockEditKeyAction('Escape', false, false, true)).toBe('none')
    expect(blockEditKeyAction('Enter', true, false, true)).toBe('none')
    expect(blockEditKeyAction('Tab', false, false, true)).toBe('none')
    expect(blockEditKeyAction('Tab', false, true, true)).toBe('none')
  })

  it('ordinary typing is never intercepted', () => {
    expect(blockEditKeyAction('a', false, false, false)).toBe('none')
    expect(blockEditKeyAction('Enter', false, true, false)).toBe('none')
  })
})

describe('indentEdit / outdentEdit — two-space Tab model (B5)', () => {
  it('indent inserts two spaces at a collapsed caret', () => {
    expect(indentEdit('abc', 1, 1)).toEqual({ value: 'a  bc', caret: 3 })
  })

  it('indent REPLACES a selection with the two spaces', () => {
    expect(indentEdit('abcdef', 2, 4)).toEqual({ value: 'ab  ef', caret: 4 })
    // Inverted selections normalize.
    expect(indentEdit('abcdef', 4, 2)).toEqual({ value: 'ab  ef', caret: 4 })
  })

  it('indent clamps out-of-range offsets instead of throwing', () => {
    expect(indentEdit('ab', 99, Number.NaN)).toEqual({ value: '  ab', caret: 2 })
  })

  it('outdent removes the current line leading two spaces, caret pulled back', () => {
    expect(outdentEdit('  abc', 4)).toEqual({ value: 'abc', caret: 2 })
    expect(outdentEdit('x\n  abc', 6)).toEqual({ value: 'x\nabc', caret: 4 })
  })

  it('outdent caret never crosses the line start', () => {
    expect(outdentEdit('  abc', 1)).toEqual({ value: 'abc', caret: 0 })
    expect(outdentEdit('x\n  abc', 3)).toEqual({ value: 'x\nabc', caret: 2 })
  })

  it('outdent is null on an unindented line (the event is still swallowed)', () => {
    expect(outdentEdit('abc', 1)).toBeNull()
    expect(outdentEdit(' abc', 2)).toBeNull() // single space is not an indent stop
    expect(outdentEdit('', 0)).toBeNull()
  })

  it('outdent at offset 0 addresses the first line (lastIndexOf edge)', () => {
    expect(outdentEdit('  abc', 0)).toEqual({ value: 'abc', caret: 0 })
    expect(outdentEdit('\n  abc', 0)).toBeNull() // line 0 is empty, not indented
  })
})

describe('blockEditSpellcheck — prose on, fences off (B5)', () => {
  it('is false only for <pre> targets', () => {
    expect(blockEditSpellcheck('PRE')).toBe(false)
    expect(blockEditSpellcheck('pre')).toBe(false)
    expect(blockEditSpellcheck('P')).toBe(true)
    expect(blockEditSpellcheck('LI')).toBe(true)
    expect(blockEditSpellcheck('H2')).toBe(true)
  })
})

describe('linkClickAction — plain click edits, ⌘-click follows (B5)', () => {
  it('editing+rendered + source-mapped + plain click → edit', () => {
    expect(linkClickAction(EDITING_RENDERED, false, true)).toBe('edit')
  })

  it('⌘-click always follows the link', () => {
    expect(linkClickAction(EDITING_RENDERED, true, true)).toBe('follow')
  })

  it('reading mode / source surface / non-mapped links follow', () => {
    expect(linkClickAction(READING, false, true)).toBe('follow')
    expect(linkClickAction({ interaction: 'editing', surface: 'source' }, false, true)).toBe(
      'follow',
    )
    // e.g. a Properties-panel link — no data-source ancestor.
    expect(linkClickAction(EDITING_RENDERED, false, false)).toBe('follow')
  })
})

describe('patchEligibility — A1: patch ONLY when every condition holds', () => {
  const eligible = {
    reason: 'apply' as const,
    hasPrevResult: true,
    hasPrevBlocks: true,
    paneMounted: true,
    preRendered: false,
    appearanceUnchanged: true,
    mermaidThemeUnchanged: true,
  }

  it('the apply-cycle happy path patches', () => {
    expect(patchEligibility(eligible)).toBe(true)
  })

  it('every violated condition forces the full remount', () => {
    expect(patchEligibility({ ...eligible, reason: 'full' })).toBe(false)
    expect(patchEligibility({ ...eligible, hasPrevResult: false })).toBe(false)
    expect(patchEligibility({ ...eligible, hasPrevBlocks: false })).toBe(false)
    expect(patchEligibility({ ...eligible, paneMounted: false })).toBe(false)
    expect(patchEligibility({ ...eligible, preRendered: true })).toBe(false)
    expect(patchEligibility({ ...eligible, appearanceUnchanged: false })).toBe(false)
    expect(patchEligibility({ ...eligible, mermaidThemeUnchanged: false })).toBe(false)
  })
})

describe('sourceRangeSequencesEqual — post-patch invariant comparison (A1)', () => {
  it('equal sequences pass; order, length and value differences fail', () => {
    const a: Array<[string, string]> = [
      ['0', '2'],
      ['2', '5'],
      ['2', '3'],
    ]
    expect(sourceRangeSequencesEqual(a, [...a])).toBe(true)
    expect(sourceRangeSequencesEqual(a, a.slice(0, 2))).toBe(false)
    expect(
      sourceRangeSequencesEqual(a, [
        ['0', '2'],
        ['2', '3'],
        ['2', '5'],
      ]),
    ).toBe(false)
    expect(
      sourceRangeSequencesEqual(a, [
        ['0', '2'],
        ['2', '5'],
        ['2', '4'],
      ]),
    ).toBe(false)
    expect(sourceRangeSequencesEqual([], [])).toBe(true)
  })
})

/* ------------------- P0.6 lazy sourceHtml — stale-state rules ---------------- */

const VALID_TOKEN = 'render-token-0001'

function validReq(over: Partial<RenderRequest> = {}): RenderRequest {
  return {
    schemaVersion: 2,
    markdown: '# hi',
    preRendered: null,
    inputTruncated: false,
    view: EDITING_RENDERED,
    capabilities: { editing: true, export: false, webToolbar: false },
    documentRevision: 3,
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

function result(over: Partial<RenderResult> = {}): RenderResult {
  return {
    html: '<p>x</p>',
    sourceHtml: '', // stale sentinel
    needsMermaid: false,
    mermaidTheme: 'default',
    properties: {},
    stats: { renderMs: 1, bytes: 2, truncated: false, mathCount: 0, mermaidCount: 0 },
    assetRefs: [],
    ...over,
  }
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
    log: (_l, message) => logs.push(message),
  }
  return { host, logs }
}

describe('refreshSourcePaneIfStale — user/host-driven switches only (P0.6)', () => {
  let sourceEl: { innerHTML: string }
  let rendererCalls: number

  beforeEach(() => {
    const { host } = makeHostStub()
    __testing.setHost(host)
    __testing.setLastRequest(validReq())
    sourceEl = { innerHTML: 'OLD-SOURCE-DOM' }
    __testing.setSourceEl(sourceEl as unknown as HTMLElement)
    __testing.setResult(result())
    __testing.setSourcePaneStale(true)
    rendererCalls = 0
    globalThis.mdpreviewRenderer = {
      renderToHTML: () => {
        rendererCalls += 1
        return result({ sourceHtml: '<pre>FRESH</pre>' })
      },
    }
  })

  afterEach(() => {
    globalThis.mdpreviewRenderer = undefined
    __testing.setSourceEl(null)
    __testing.setResult(null)
    __testing.setSourcePaneStale(false)
    __testing.setLastRequest(null)
  })

  it('a switch to SOURCE while stale re-renders synchronously and updates bookkeeping', () => {
    __testing.refreshSourcePaneIfStale('source')
    expect(rendererCalls).toBe(1)
    expect(sourceEl.innerHTML).toBe('<pre>FRESH</pre>')
    // ONLY sourceHtml changes in the stored result (html/prevBlocks stay valid).
    expect(__testing.result()?.sourceHtml).toBe('<pre>FRESH</pre>')
    expect(__testing.result()?.html).toBe('<p>x</p>')
    expect(__testing.sourcePaneStale()).toBe(false)
  })

  it('a switch to RENDERED never re-renders (nothing to reveal)', () => {
    __testing.refreshSourcePaneIfStale('rendered')
    expect(rendererCalls).toBe(0)
    expect(sourceEl.innerHTML).toBe('OLD-SOURCE-DOM')
    expect(__testing.sourcePaneStale()).toBe(true)
  })

  it('a non-stale pane never re-renders (idempotent)', () => {
    __testing.setSourcePaneStale(false)
    __testing.refreshSourcePaneIfStale('source')
    expect(rendererCalls).toBe(0)
    expect(sourceEl.innerHTML).toBe('OLD-SOURCE-DOM')
  })

  it('a missing renderer keeps the stale DOM rather than blanking it', () => {
    globalThis.mdpreviewRenderer = undefined
    __testing.refreshSourcePaneIfStale('source')
    expect(sourceEl.innerHTML).toBe('OLD-SOURCE-DOM')
    expect(__testing.sourcePaneStale()).toBe(true)
  })

  it('a throwing renderer logs and keeps the stale DOM (never a blank pane)', () => {
    globalThis.mdpreviewRenderer = {
      renderToHTML: () => {
        throw new Error('boom')
      },
    }
    __testing.refreshSourcePaneIfStale('source')
    expect(sourceEl.innerHTML).toBe('OLD-SOURCE-DOM')
    expect(__testing.sourcePaneStale()).toBe(true)
  })
})
