import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import {
  ariaLiveValue,
  blockEditAriaLabel,
  deriveHeadingContext,
  settleOpenBlockEdit,
  __testing,
  type BlockContextProbe,
} from '../../src/bridge/viewer-entry'
import type { ActiveBlockEdit } from '../../src/edit/blockedit'
import type { HostShim, ViewState } from '../../src/bridge/host-contract'

const EDITING_RENDERED: ViewState = { interaction: 'editing', surface: 'rendered' }

/** Minimal host stub — a11y close-path tests only need the notification sinks. */
function makeHostStub(): HostShim {
  return {
    notifyReady: () => {},
    notifyRendered: () => {},
    notifyError: () => {},
    openExternal: () => {},
    notifyModeChanged: () => {},
    notifyEditApplied: () => {},
    notifyEditBlockStarted: () => {},
    notifyEditBlockCancelled: () => {},
    requestOpenInApp: () => {},
    log: () => {},
  }
}

describe('ariaLiveValue — scope announcements away from edit-driven re-renders', () => {
  it('is polite for reading-mode renders (the Quick Look/default case)', () => {
    expect(ariaLiveValue('reading', false)).toBe('polite')
  })

  it('is off while the editing interaction is active (every block-edit re-render)', () => {
    expect(ariaLiveValue('editing', false)).toBe('off')
    expect(ariaLiveValue('editing', true)).toBe('off')
  })

  it('is off while the edit cycle is busy, even in reading mode (P0.2: committing AND applying — the patch path announces nothing)', () => {
    expect(ariaLiveValue('reading', true)).toBe('off')
  })
})

describe('blockEditAriaLabel — textarea accessible name', () => {
  it('is the plain label without heading context', () => {
    expect(blockEditAriaLabel(null)).toBe('Edit Markdown block')
  })

  it('appends the originating heading context when available', () => {
    expect(blockEditAriaLabel('Install')).toBe('Edit Markdown block — Install')
  })
})

describe('deriveHeadingContext — cheap heading lookup for the edit textarea', () => {
  function probe(
    tagName: string,
    textContent: string | null,
    previousElementSibling: BlockContextProbe | null = null,
  ): BlockContextProbe {
    return { tagName, textContent, previousElementSibling }
  }

  it('uses the block itself when it IS a heading', () => {
    expect(deriveHeadingContext(probe('H2', '  Install steps '))).toBe('Install steps')
    expect(deriveHeadingContext(probe('h3', 'lowercase tagName too'))).toBe(
      'lowercase tagName too',
    )
  })

  it('walks previous siblings to the nearest heading', () => {
    const h1 = probe('H1', 'Title')
    const para = probe('P', 'text', h1)
    const list = probe('UL', 'items', para)
    expect(deriveHeadingContext(list)).toBe('Title')
  })

  it('returns null when no preceding heading exists', () => {
    expect(deriveHeadingContext(probe('P', 'orphan paragraph'))).toBeNull()
    expect(deriveHeadingContext(null)).toBeNull()
  })

  it('returns null for a heading with no usable text', () => {
    expect(deriveHeadingContext(probe('H2', '   '))).toBeNull()
    expect(deriveHeadingContext(probe('H2', null))).toBeNull()
  })

  it('collapses whitespace and truncates long headings', () => {
    expect(deriveHeadingContext(probe('H2', 'a\n  b\t c'))).toBe('a b c')
    const long = 'x'.repeat(200)
    const derived = deriveHeadingContext(probe('H2', long))
    expect(derived).toHaveLength(80)
    expect(derived?.endsWith('…')).toBe(true)
  })

  it('never mistakes non-headings (HR, HEADER) for headings', () => {
    expect(deriveHeadingContext(probe('HR', 'x'))).toBeNull()
    expect(deriveHeadingContext(probe('HEADER', 'x'))).toBeNull()
    expect(deriveHeadingContext(probe('H7', 'x'))).toBeNull()
  })
})

describe('block-edit close — focus returns to the restored block, never <body>', () => {
  function openEdit(over: Partial<ActiveBlockEdit> = {}): ActiveBlockEdit {
    return {
      editId: 'edit-0123456789abcdef',
      startLine: 2,
      endLine: 4,
      originalText: 'seed',
      ...over,
    }
  }

  /** Structural swap fakes with focus/removeAttribute spies on the restored block. */
  function fakeSwapDom(value: string): {
    dom: {
      textarea: { value: string; replaceWith(...nodes: unknown[]): void }
      original: unknown
      mode?: 'swap-element' | 'swap-children'
    }
    restoredWith: unknown[]
    focusCalls: number[]
    removedAttrs: string[]
  } {
    const restoredWith: unknown[] = []
    const focusCalls: number[] = []
    const removedAttrs: string[] = []
    const original = {
      tag: 'original-block',
      focus: () => focusCalls.push(restoredWith.length),
      removeAttribute: (name: string) => removedAttrs.push(name),
    }
    return {
      dom: {
        textarea: { value, replaceWith: (...nodes: unknown[]) => restoredWith.push(...nodes) },
        original,
        mode: 'swap-element',
      },
      restoredWith,
      focusCalls,
      removedAttrs,
    }
  }

  beforeEach(() => {
    __testing.setHost(makeHostStub())
    __testing.setLastRequest(null)
    __testing.setEditFixture({
      view: EDITING_RENDERED,
      capabilities: { editing: true, export: false, webToolbar: false },
      markdown: 'zero\none\ntwo\nthree\n',
      documentRevision: 1,
    })
    __testing.setOpenBlockEdit(null, null)
    __testing.setEditCycle({ phase: 'idle' })
    __testing.disposeGhost()
    __testing.clearPendingFocusRoot()
  })

  afterEach(() => {
    __testing.disposeGhost()
    __testing.setEditCycle({ phase: 'idle' })
  })

  it('cancel restores the block, focuses it AND removes the transient tabindex (P0.4)', () => {
    const { dom, restoredWith, focusCalls, removedAttrs } = fakeSwapDom('changed')
    __testing.setOpenBlockEdit(openEdit(), dom)

    __testing.closeOpenBlockEdit('cancel')

    expect(restoredWith).toEqual([dom.original])
    // focus ran exactly once, AFTER the block was already back in the tree.
    expect(focusCalls).toEqual([1])
    // P0.4: the tabindex="-1" focus-return stamp never outlives the edit.
    expect(removedAttrs).toContain('tabindex')
    expect(__testing.pendingFocusRoot()).toBe(false)
  })

  it('a dirty commit keeps focus in the ghost and arms the root focus only for the REMOUNT fallback', () => {
    const { dom, focusCalls, restoredWith } = fakeSwapDom('changed text')
    __testing.setOpenBlockEdit(openEdit(), dom)

    settleOpenBlockEdit()

    // A2: the ghost keeps the user's place — no restore, no focus juggling now;
    // the patch path will focus the patched-in replacement block instead (A1),
    // and pendingFocusRoot covers the full-remount fallback.
    expect(restoredWith).toEqual([])
    expect(focusCalls).toEqual([])
    expect(__testing.ghost()).not.toBeNull()
    expect(__testing.pendingFocusRoot()).toBe(true)
  })

  it('a noop commit (cancel path) does not arm the root focus restore', () => {
    const { dom } = fakeSwapDom('seed')
    __testing.setOpenBlockEdit(openEdit({ originalText: 'seed' }), dom)

    settleOpenBlockEdit()

    expect(__testing.pendingFocusRoot()).toBe(false)
  })

  it('tolerates a restored block without focus()/removeAttribute() (structural fakes, exotic nodes)', () => {
    const restoredWith: unknown[] = []
    const dom = {
      textarea: { value: 'changed', replaceWith: (...n: unknown[]) => restoredWith.push(...n) },
      original: { tag: 'no-focus-block' },
    }
    __testing.setOpenBlockEdit(openEdit(), dom)
    expect(() => __testing.closeOpenBlockEdit('cancel')).not.toThrow()
    expect(restoredWith).toEqual([dom.original])
  })

  it('the ghost timeout restore focuses the restored block and announces (A2)', async () => {
    const status = { textContent: '' as string | null }
    __testing.setStatusNode(status)
    __testing.setConvergenceTimeout(15)
    try {
      const { dom, restoredWith, focusCalls } = fakeSwapDom('changed text')
      __testing.setOpenBlockEdit(openEdit(), dom)
      settleOpenBlockEdit()
      expect(__testing.ghost()).not.toBeNull()

      await new Promise((resolve) => setTimeout(resolve, 60))

      expect(restoredWith).toEqual([dom.original])
      expect(focusCalls).toHaveLength(1)
      expect(__testing.ghost()).toBeNull()
      expect(status.textContent).toContain('could not be applied')
      // The bound also forces the machine idle so editing un-wedges.
      expect(__testing.editCycle()).toEqual({ phase: 'idle' })
    } finally {
      __testing.setConvergenceTimeout(10_000)
      __testing.setStatusNode(null)
    }
  })
})
