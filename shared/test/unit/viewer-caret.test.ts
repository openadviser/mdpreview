/**
 * B3 caret-at-click glue — the hub's visible-text walk + seed-offset mapping,
 * probed with STRUCTURAL nodes (no DOM): the walk is manual recursion precisely
 * so these probes work. The pure line/LCS math itself lives in caretmap.test.ts;
 * here we test the glue's ladder: walk → ordinal/line/offset → seed offset,
 * and that every failure rung degrades instead of throwing.
 */
import { describe, it, expect } from 'vitest'
import {
  computeVisibleCaretContext,
  mapVisibleCaretToSeedOffset,
  type CaretWalkNode,
  type VisibleCaretContext,
} from '../../src/bridge/viewer-entry'
import { ALIGN_MAX_CHARS } from '../../src/edit/caretmap'

/** Structural text node. */
function text(value: string): CaretWalkNode {
  return { nodeType: 3, nodeValue: value, firstChild: null, nextSibling: null }
}

/** Structural element node; wires children's nextSibling in order. */
function el(
  tagName: string,
  children: CaretWalkNode[],
  attrs: Record<string, string> = {},
): CaretWalkNode {
  for (let i = 0; i < children.length - 1; i++) {
    ;(children[i] as { nextSibling: CaretWalkNode | null }).nextSibling = children[i + 1]
  }
  if (children.length > 0) {
    ;(children[children.length - 1] as { nextSibling: CaretWalkNode | null }).nextSibling = null
  }
  return {
    nodeType: 1,
    tagName: tagName.toUpperCase(),
    firstChild: children[0] ?? null,
    nextSibling: null,
    getAttribute: (name: string) => attrs[name] ?? null,
  }
}

describe('computeVisibleCaretContext — visible walk (line ordinals, opaque atoms)', () => {
  it('plain paragraph: caret in the only text node, offset preserved', () => {
    const t = text('Hello world')
    const block = el('p', [t])
    expect(computeVisibleCaretContext(block, t, 3)).toEqual({
      lineOrdinal: 0,
      visibleLine: 'Hello world',
      visibleOffset: 3,
    })
  })

  it('inline markup: offsets accumulate across element boundaries', () => {
    const bold = text('bold')
    const block = el('p', [text('Hello '), el('em', [bold]), text(' end')])
    expect(computeVisibleCaretContext(block, bold, 2)).toEqual({
      lineOrdinal: 0,
      visibleLine: 'Hello bold end',
      visibleOffset: 8,
    })
  })

  it('list items are line boundaries; formatting whitespace is not text', () => {
    const b = text('item b')
    // markdown-it emits newline text nodes between the <li>s — they must not
    // pollute the line text or fake a non-empty line 0.
    const block = el('ul', [
      text('\n'),
      el('li', [text('item a')]),
      text('\n'),
      el('li', [b]),
      text('\n'),
    ])
    expect(computeVisibleCaretContext(block, b, 4)).toEqual({
      lineOrdinal: 1,
      visibleLine: 'item b',
      visibleOffset: 4,
    })
  })

  it('nested list items advance the ordinal in DOM order (== source order)', () => {
    const c = text('c')
    const block = el('ul', [
      el('li', [text('a'), el('ul', [el('li', [text('b')])])]),
      el('li', [c]),
    ])
    expect(computeVisibleCaretContext(block, c, 1)).toEqual({
      lineOrdinal: 2,
      visibleLine: 'c',
      visibleOffset: 1,
    })
  })

  it('<br> always breaks the line (br-run model)', () => {
    const b = text('second')
    const block = el('p', [text('first'), el('br', []), b])
    expect(computeVisibleCaretContext(block, b, 0)).toEqual({
      lineOrdinal: 1,
      visibleLine: 'second',
      visibleOffset: 0,
    })
  })

  it('a caret INSIDE an opaque atom resolves to the atom start, and its text is not counted', () => {
    const codeText = text('let x = 1')
    const block = el('p', [text('see '), el('code', [codeText]), text(' here')])
    expect(computeVisibleCaretContext(block, codeText, 5)).toEqual({
      lineOrdinal: 0,
      visibleLine: 'see  here', // code span consumed — contributes no visible text
      visibleOffset: 4,
    })
  })

  it('aria-hidden and class-token atoms (katex/tag) are opaque; "taggy" is not', () => {
    const hidden = text('invisible')
    const after = text('after')
    const block = el('p', [
      el('span', [hidden], { 'aria-hidden': 'true' }),
      el('span', [text('shown')], { class: 'taggy' }),
      after,
    ])
    expect(computeVisibleCaretContext(block, after, 2)).toEqual({
      lineOrdinal: 0,
      visibleLine: 'shownafter',
      visibleOffset: 7,
    })
    // Caret inside the hidden span → its (empty) start position.
    expect(computeVisibleCaretContext(block, hidden, 4)).toEqual({
      lineOrdinal: 0,
      visibleLine: 'shownafter',
      visibleOffset: 0,
    })
  })

  it('element-anchored caret positions resolve via the child index', () => {
    const block = el('p', [text('ab'), el('em', [text('cd')]), text('ef')])
    // Offset 1 = before the <em> child → after 'ab'.
    expect(computeVisibleCaretContext(block, block, 1)).toEqual({
      lineOrdinal: 0,
      visibleLine: 'abcdef',
      visibleOffset: 2,
    })
    // Offset past the children clamps to the end.
    expect(computeVisibleCaretContext(block, block, 99)).toEqual({
      lineOrdinal: 0,
      visibleLine: 'abcdef',
      visibleOffset: 6,
    })
  })

  it('returns null when the caret node is not in the block (next ladder rung decides)', () => {
    const stray = text('elsewhere')
    const block = el('p', [text('content')])
    expect(computeVisibleCaretContext(block, stray, 0)).toBeNull()
    expect(computeVisibleCaretContext(block, null, 0)).toBeNull()
  })

  it('clamps a NaN/oversized text offset instead of throwing (never-throws ladder)', () => {
    const t = text('abc')
    const block = el('p', [t])
    expect(computeVisibleCaretContext(block, t, Number.NaN)?.visibleOffset).toBe(0)
    expect(computeVisibleCaretContext(block, t, 99)?.visibleOffset).toBe(3)
  })
})

describe('mapVisibleCaretToSeedOffset — visible context → textarea seed offset', () => {
  function ctx(over: Partial<VisibleCaretContext>): VisibleCaretContext {
    return { lineOrdinal: 0, visibleLine: '', visibleOffset: 0, ...over }
  }

  it('maps through the resolved line + within-line LCS (list marker consumed)', () => {
    const seed = '- alpha\n- beta'
    const offset = mapVisibleCaretToSeedOffset(
      seed,
      ctx({ lineOrdinal: 1, visibleLine: 'beta', visibleOffset: 2 }),
    )
    // Line 1 starts at 8; 'beta' aligns to '- beta' at +2 → caret before 'ta'.
    expect(offset).toBe(12)
    expect(seed.slice(offset)).toBe('ta')
  })

  it('identity-ish prose maps 1:1', () => {
    const seed = 'plain prose line'
    expect(
      mapVisibleCaretToSeedOffset(seed, ctx({ visibleLine: seed, visibleOffset: 6 })),
    ).toBe(6)
  })

  it('an overshooting ordinal clamps to the last seed line (render merged lines)', () => {
    const seed = 'one\ntwo'
    const offset = mapVisibleCaretToSeedOffset(
      seed,
      ctx({ lineOrdinal: 9, visibleLine: 'two', visibleOffset: 1 }),
    )
    expect(offset).toBe(5) // line 1 start (4) + 1
  })

  it('lines beyond ALIGN_MAX_CHARS prefer the LINE-START fallback (no capped LCS guess)', () => {
    const long = 'x'.repeat(ALIGN_MAX_CHARS + 1)
    const seed = `first\n${long}`
    expect(
      mapVisibleCaretToSeedOffset(
        seed,
        ctx({ lineOrdinal: 1, visibleLine: long, visibleOffset: 400 }),
      ),
    ).toBe(6) // start of line 1
  })

  it('result is always within [0, seed.length]', () => {
    const seed = 'ab'
    for (const visibleOffset of [-5, 0, 1, 99]) {
      const offset = mapVisibleCaretToSeedOffset(
        seed,
        ctx({ visibleLine: 'ab', visibleOffset }),
      )
      expect(offset).toBeGreaterThanOrEqual(0)
      expect(offset).toBeLessThanOrEqual(seed.length)
    }
  })

  it('empty seed degrades to 0 (caretFallback bounds)', () => {
    expect(mapVisibleCaretToSeedOffset('', ctx({ visibleLine: 'x', visibleOffset: 1 }))).toBe(0)
  })
})
