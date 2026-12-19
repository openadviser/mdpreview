import { describe, it, expect } from 'vitest'
import {
  normalizeBlock,
  containsMermaid,
  diffBlocks,
  type PatchOp,
} from '../../src/edit/dompatch'

/**
 * Pure array replay of the op list — the reference semantics the DOM
 * application must reproduce: keep copies the PREV string (live node survives),
 * replace/insert take the NEXT string, remove drops. Fills a next-length array;
 * throws on double-writes so coverage bugs can't cancel out.
 */
function replay(prev: string[], next: string[], ops: PatchOp[]): string[] {
  const out = new Array<string | undefined>(next.length)
  const consumedPrev = new Set<number>()
  const takePrev = (i: number) => {
    if (i < 0 || i >= prev.length) throw new Error(`prevIndex ${i} out of range`)
    if (consumedPrev.has(i)) throw new Error(`prevIndex ${i} consumed twice`)
    consumedPrev.add(i)
  }
  const write = (j: number, value: string) => {
    if (j < 0 || j >= next.length) throw new Error(`nextIndex ${j} out of range`)
    if (out[j] !== undefined) throw new Error(`nextIndex ${j} written twice`)
    out[j] = value
  }
  for (const op of ops) {
    switch (op.kind) {
      case 'keep':
        takePrev(op.prevIndex)
        write(op.nextIndex, prev[op.prevIndex])
        break
      case 'replace':
        takePrev(op.prevIndex)
        write(op.nextIndex, next[op.nextIndex])
        break
      case 'insert':
        write(op.nextIndex, next[op.nextIndex])
        break
      case 'remove':
        takePrev(op.prevIndex)
        break
    }
  }
  // Every prev consumed, every next produced — total coverage.
  expect(consumedPrev.size).toBe(prev.length)
  for (let j = 0; j < next.length; j++) {
    if (out[j] === undefined) throw new Error(`nextIndex ${j} never written`)
  }
  return out as string[]
}

/** Mulberry32 — tiny seeded PRNG so fuzz failures replay deterministically. */
function prng(seed: number): () => number {
  let a = seed >>> 0
  return () => {
    a = (a + 0x6d2b79f5) >>> 0
    let t = a
    t = Math.imul(t ^ (t >>> 15), t | 1)
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61)
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

describe('normalizeBlock — comparison-only data-source-* strip', () => {
  it('strips the leading-tag attrs source-map.ts injects', () => {
    expect(normalizeBlock('<p data-source-start="0" data-source-end="3">hi</p>')).toBe('<p>hi</p>')
  })

  it('strips GLOBALLY — nested list items carry their own attrs (P0.1)', () => {
    const html =
      '<ul data-source-start="0" data-source-end="4">' +
      '<li data-source-start="0" data-source-end="2">a' +
      '<ul><li data-source-start="1" data-source-end="2">b</li></ul></li>' +
      '<li data-source-start="2" data-source-end="4">c</li></ul>'
    expect(normalizeBlock(html)).toBe('<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>')
  })

  it('makes blocks differing ONLY in line numbers compare equal (the shifted-attrs case)', () => {
    const a = '<ul data-source-start="0" data-source-end="2"><li data-source-start="0" data-source-end="1">x</li></ul>'
    const b = '<ul data-source-start="5" data-source-end="7"><li data-source-start="5" data-source-end="6">x</li></ul>'
    expect(normalizeBlock(a)).toBe(normalizeBlock(b))
  })

  it('leaves content and other attributes untouched', () => {
    expect(normalizeBlock('<pre class="mermaid" data-source-start="1" data-source-end="2">g</pre>')).toBe(
      '<pre class="mermaid">g</pre>',
    )
    expect(normalizeBlock('<p>no attrs</p>')).toBe('<p>no attrs</p>')
  })
})

describe('containsMermaid — placeholder detection (renderer-emitted shape)', () => {
  it('detects the fence override output, with and without injected source attrs', () => {
    expect(containsMermaid('<pre class="mermaid">graph TD;</pre>')).toBe(true)
    expect(
      containsMermaid('<pre class="mermaid" data-source-start="0" data-source-end="3">graph</pre>'),
    ).toBe(true)
  })

  it('detects a placeholder nested inside a bigger block', () => {
    expect(containsMermaid('<blockquote><pre class="mermaid">g</pre></blockquote>')).toBe(true)
  })

  it('never false-positives on escaped occurrences inside code blocks', () => {
    // escapeHtml turns the quotes into &quot; — the raw substring cannot appear.
    expect(containsMermaid('<pre><code>&lt;pre class=&quot;mermaid&quot;&gt;</code></pre>')).toBe(false)
    expect(containsMermaid('<p>the word mermaid alone</p>')).toBe(false)
  })
})

describe('diffBlocks — single-window prefix/suffix diff', () => {
  it('identical arrays → all keeps, identity indexMap', () => {
    const blocks = ['<p>a</p>', '<p>b</p>', '<p>c</p>']
    const { ops, indexMap } = diffBlocks(blocks, [...blocks])
    expect(ops).toEqual([
      { kind: 'keep', prevIndex: 0, nextIndex: 0 },
      { kind: 'keep', prevIndex: 1, nextIndex: 1 },
      { kind: 'keep', prevIndex: 2, nextIndex: 2 },
    ])
    expect([...indexMap.entries()]).toEqual([[0, 0], [1, 1], [2, 2]])
  })

  it('identical modulo data-source-* attrs → still all keeps (normalized comparison)', () => {
    const prev = ['<p data-source-start="0" data-source-end="1">a</p>']
    const next = ['<p data-source-start="4" data-source-end="5">a</p>']
    expect(diffBlocks(prev, next).ops).toEqual([{ kind: 'keep', prevIndex: 0, nextIndex: 0 }])
  })

  it('single-block change → a single replace between keep runs', () => {
    const prev = ['<p>a</p>', '<p>OLD</p>', '<p>c</p>']
    const next = ['<p>a</p>', '<p>NEW</p>', '<p>c</p>']
    const { ops, indexMap } = diffBlocks(prev, next)
    expect(ops).toEqual([
      { kind: 'keep', prevIndex: 0, nextIndex: 0 },
      { kind: 'replace', prevIndex: 1, nextIndex: 1 },
      { kind: 'keep', prevIndex: 2, nextIndex: 2 },
    ])
    expect(indexMap.get(1)).toBe(1)
  })

  it('pure insert → keeps around a single insert before the suffix', () => {
    const prev = ['<p>a</p>', '<p>c</p>']
    const next = ['<p>a</p>', '<p>b</p>', '<p>c</p>']
    const { ops, indexMap } = diffBlocks(prev, next)
    expect(ops).toEqual([
      { kind: 'keep', prevIndex: 0, nextIndex: 0 },
      { kind: 'insert', nextIndex: 1, atPrev: 1 },
      { kind: 'keep', prevIndex: 1, nextIndex: 2 },
    ])
    // The suffix keep SHIFTS: prev 1 → next 2 (A3 relocation depends on this).
    expect(indexMap.get(1)).toBe(2)
  })

  it('pure remove → keeps around a single remove', () => {
    const prev = ['<p>a</p>', '<p>b</p>', '<p>c</p>']
    const next = ['<p>a</p>', '<p>c</p>']
    const { ops, indexMap } = diffBlocks(prev, next)
    expect(ops).toEqual([
      { kind: 'keep', prevIndex: 0, nextIndex: 0 },
      { kind: 'remove', prevIndex: 1 },
      { kind: 'keep', prevIndex: 2, nextIndex: 1 },
    ])
    expect(indexMap.has(1)).toBe(false) // removed blocks vanish from the map
  })

  it('block split (1 → 2): replace + insert in one window', () => {
    const prev = ['<p>a</p>', '<p>bc</p>', '<p>d</p>']
    const next = ['<p>a</p>', '<p>b</p>', '<p>c</p>', '<p>d</p>']
    const { ops } = diffBlocks(prev, next)
    expect(ops).toEqual([
      { kind: 'keep', prevIndex: 0, nextIndex: 0 },
      { kind: 'replace', prevIndex: 1, nextIndex: 1 },
      { kind: 'insert', nextIndex: 2, atPrev: 2 },
      { kind: 'keep', prevIndex: 2, nextIndex: 3 },
    ])
  })

  it('empty ↔ non-empty edges', () => {
    expect(diffBlocks([], []).ops).toEqual([])
    expect(diffBlocks([], ['<p>a</p>']).ops).toEqual([{ kind: 'insert', nextIndex: 0, atPrev: 0 }])
    expect(diffBlocks(['<p>a</p>'], []).ops).toEqual([{ kind: 'remove', prevIndex: 0 }])
  })

  it('overlap clamp: identical runs (hr,hr,hr) with an insert never double-claim elements', () => {
    const hr = '<hr>'
    // prefix would claim all 3, lcsSuffix would ALSO claim 3 of prev — clamp
    // must cut the suffix so the windows stay non-negative.
    const { ops } = diffBlocks([hr, hr, hr], [hr, hr, hr, hr])
    expect(replay([hr, hr, hr], [hr, hr, hr, hr], ops)).toEqual([hr, hr, hr, hr])
    const inserts = ops.filter((o) => o.kind === 'insert')
    expect(inserts).toHaveLength(1)
  })

  it('overlap clamp: shrinking an identical run', () => {
    const hr = '<hr>'
    const { ops } = diffBlocks([hr, hr, hr, hr], [hr, hr])
    expect(replay([hr, hr, hr, hr], [hr, hr], ops)).toEqual([hr, hr])
    expect(ops.filter((o) => o.kind === 'remove')).toHaveLength(2)
  })
})

describe('diffBlocks — property/fuzz (seeded)', () => {
  // Small pool WITH duplicates on purpose: identical runs are the clamp's
  // adversarial case. Some blocks carry data-source attrs, some contain mermaid.
  const POOL = [
    '<hr>',
    '<hr>',
    '<p data-source-start="0" data-source-end="1">alpha</p>',
    '<p data-source-start="1" data-source-end="2">beta</p>',
    '<h2 data-source-start="2" data-source-end="3">head</h2>',
    '<ul data-source-start="3" data-source-end="5"><li data-source-start="3" data-source-end="4">x</li></ul>',
    '<pre class="mermaid" data-source-start="5" data-source-end="8">graph TD;</pre>',
    '<blockquote><p>q</p></blockquote>',
  ]

  function randomBlocks(rand: () => number, maxLen = 12): string[] {
    const len = Math.floor(rand() * (maxLen + 1))
    return Array.from({ length: len }, () => POOL[Math.floor(rand() * POOL.length)])
  }

  /** One contiguous single-window mutation — exactly what an edit commit produces. */
  function mutate(rand: () => number, prev: string[]): string[] {
    const next = [...prev]
    const kind = Math.floor(rand() * 3)
    const at = Math.floor(rand() * (prev.length + 1))
    const span = Math.floor(rand() * 3)
    const replacement = Array.from(
      { length: Math.floor(rand() * 3) },
      () => POOL[Math.floor(rand() * POOL.length)],
    )
    if (kind === 0 && prev.length > 0) {
      // replace a run
      next.splice(Math.min(at, prev.length - 1), Math.max(1, span), ...replacement)
    } else if (kind === 1) {
      // insert a run
      next.splice(at, 0, ...replacement)
    } else if (prev.length > 0) {
      // remove a run
      next.splice(Math.min(at, prev.length - 1), Math.max(1, span))
    }
    return next
  }

  it('replayed ops ≡ next, indexMap consistent, windows never negative (1000 cases)', () => {
    const rand = prng(0xd0e5eed)
    for (let round = 0; round < 1000; round++) {
      const prev = randomBlocks(rand)
      const next = round % 4 === 0 ? randomBlocks(rand) : mutate(rand, prev) // unrelated pairs too
      const { ops, indexMap } = diffBlocks(prev, next)

      // Replay reproduces next exactly (replay itself asserts total coverage,
      // no double-consume, in-range indices — i.e. windows never went negative).
      const replayed = replay(prev, next, ops)
      expect(replayed.map(normalizeBlock)).toEqual(next.map(normalizeBlock))

      for (const op of ops) {
        if (op.kind === 'keep') {
          // keeps really are equal modulo normalization…
          expect(normalizeBlock(prev[op.prevIndex])).toBe(normalizeBlock(next[op.nextIndex]))
          // …and the map agrees with the op.
          expect(indexMap.get(op.prevIndex)).toBe(op.nextIndex)
        } else if (op.kind === 'replace') {
          expect(indexMap.get(op.prevIndex)).toBe(op.nextIndex)
        } else if (op.kind === 'remove') {
          expect(indexMap.has(op.prevIndex)).toBe(false)
        }
      }
      // indexMap holds EXACTLY the surviving prev indices.
      const surviving = ops.filter((o) => o.kind === 'keep' || o.kind === 'replace')
      expect(indexMap.size).toBe(surviving.length)
    }
  })

  it('single-block change always yields a single-element replace window (500 cases)', () => {
    const rand = prng(0xbadc0de)
    for (let round = 0; round < 500; round++) {
      const prev = randomBlocks(rand, 10)
      if (prev.length === 0) continue
      const i = Math.floor(rand() * prev.length)
      // A guaranteed-unique block so no accidental prefix/suffix absorption.
      const next = [...prev]
      next[i] = `<p>changed-${round}</p>`
      const { ops } = diffBlocks(prev, next)
      const nonKeep = ops.filter((o) => o.kind !== 'keep')
      expect(nonKeep).toEqual([{ kind: 'replace', prevIndex: i, nextIndex: i }])
      expect(ops).toHaveLength(prev.length)
    }
  })

  it('ops arrive in document order (nextIndex non-decreasing across producing ops)', () => {
    const rand = prng(0x5eed)
    for (let round = 0; round < 200; round++) {
      const prev = randomBlocks(rand)
      const next = mutate(rand, prev)
      const producing = diffBlocks(prev, next).ops.filter(
        (o): o is Exclude<PatchOp, { kind: 'remove' }> => o.kind !== 'remove',
      )
      for (let k = 1; k < producing.length; k++) {
        expect(producing[k].nextIndex).toBeGreaterThan(producing[k - 1].nextIndex)
      }
    }
  })
})
