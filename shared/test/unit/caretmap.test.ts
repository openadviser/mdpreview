import { describe, it, expect } from 'vitest'
import {
  ALIGN_MAX_CHARS,
  isOpaqueAtom,
  resolveSourceLineByOrdinal,
  alignWithinLine,
  lineStartOffset,
  caretFallback,
} from '../../src/edit/caretmap'

/** Mulberry32 — deterministic fuzz (no Math.random). */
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

describe('isOpaqueAtom — atoms the visible walk skips (B3 step 4)', () => {
  it('matches the locked atom list by tag', () => {
    expect(isOpaqueAtom('svg', '', null)).toBe(true)
    expect(isOpaqueAtom('SVG', '', null)).toBe(true) // DOM reports HTML tags uppercase
    expect(isOpaqueAtom('IMG', '', null)).toBe(true)
    expect(isOpaqueAtom('CODE', '', null)).toBe(true)
  })

  it('matches by class TOKEN — never substring', () => {
    expect(isOpaqueAtom('SPAN', 'katex', null)).toBe(true)
    expect(isOpaqueAtom('PRE', 'mermaid', null)).toBe(true)
    expect(isOpaqueAtom('A', 'wikilink broken', null)).toBe(true)
    expect(isOpaqueAtom('SPAN', 'hl tag', null)).toBe(true)
    // user-content classes that merely CONTAIN an atom name must not match
    expect(isOpaqueAtom('SPAN', 'taggy', null)).toBe(false)
    expect(isOpaqueAtom('SPAN', 'katex-like', null)).toBe(false)
  })

  it('matches [aria-hidden="true"] literally — only the exact value hides', () => {
    expect(isOpaqueAtom('SPAN', '', 'true')).toBe(true)
    expect(isOpaqueAtom('SPAN', '', 'false')).toBe(false)
    expect(isOpaqueAtom('SPAN', '', null)).toBe(false)
    expect(isOpaqueAtom('SPAN', '', '')).toBe(false)
  })

  it('plain prose containers are transparent', () => {
    expect(isOpaqueAtom('P', '', null)).toBe(false)
    expect(isOpaqueAtom('EM', '', null)).toBe(false)
    expect(isOpaqueAtom('A', '', null)).toBe(false)
  })
})

describe('resolveSourceLineByOrdinal — clamped ordinal → seed line index', () => {
  const lines = ['- one', '- two', '- three']

  it('resolves in-range ordinals directly (DOM order == source order in a block)', () => {
    expect(resolveSourceLineByOrdinal(lines, 0)).toBe(0)
    expect(resolveSourceLineByOrdinal(lines, 2)).toBe(2)
  })

  it('clamps overshoot to the last line (rendering can merge/drop lines)', () => {
    expect(resolveSourceLineByOrdinal(lines, 3)).toBe(2)
    expect(resolveSourceLineByOrdinal(lines, 999)).toBe(2)
  })

  it('clamps invalid input to 0 and tolerates empty seeds', () => {
    expect(resolveSourceLineByOrdinal(lines, -1)).toBe(0)
    expect(resolveSourceLineByOrdinal(lines, Number.NaN)).toBe(0)
    expect(resolveSourceLineByOrdinal(lines, 1.7)).toBe(1) // floors, never rounds up past a line
    expect(resolveSourceLineByOrdinal([], 5)).toBe(0)
  })
})

describe('alignWithinLine — within-line LCS mapping', () => {
  it('is the identity when visible === source (plain prose, no inline markup)', () => {
    const line = 'plain prose with no markup'
    for (const k of [0, 5, 11, line.length]) {
      expect(alignWithinLine(line, line, k)).toBe(k)
    }
  })

  it('maps through consumed emphasis markers (**bold**)', () => {
    // visible "bold text" ← source "**bold text**"
    expect(alignWithinLine('bold text', '**bold text**', 0)).toBe(2)
    expect(alignWithinLine('bold text', '**bold text**', 4)).toBe(6)
    expect(alignWithinLine('bold text', '**bold text**', 9)).toBe(11)
  })

  it('maps through link syntax ([text](url))', () => {
    // visible "see docs here" ← source "see [docs](https://x) here"
    const src = 'see [docs](https://x) here'
    expect(alignWithinLine('see docs here', src, 0)).toBe(0)
    expect(alignWithinLine('see docs here', src, 4)).toBe(5) // before 'd' of docs
    expect(alignWithinLine('see docs here', src, 6)).toBe(7) // inside 'docs'
    // The space AFTER "docs" pairs with the source space after the URL (plain
    // LCS, no grammar — locked): caret 8 lands past "(https://x)".
    expect(alignWithinLine('see docs here', src, 8)).toBe(21)
  })

  it('clamps out-of-range and non-finite offsets instead of throwing', () => {
    expect(alignWithinLine('abc', 'abc', -5)).toBe(0)
    expect(alignWithinLine('abc', 'abc', 99)).toBe(3)
    expect(alignWithinLine('abc', 'abc', Number.NaN)).toBe(0)
  })

  it('handles empty sides', () => {
    expect(alignWithinLine('', 'source', 0)).toBe(0)
    expect(alignWithinLine('visible', '', 3)).toBe(0)
    expect(alignWithinLine('', '', 0)).toBe(0)
  })

  it('truncates oversize inputs safely (hard cap) and stays in bounds', () => {
    const long = 'x'.repeat(ALIGN_MAX_CHARS * 3)
    const out = alignWithinLine(long, long + 'tail', long.length)
    expect(out).toBeGreaterThanOrEqual(0)
    expect(out).toBeLessThanOrEqual((long + 'tail').length)
  })

  describe('properties (seeded fuzz)', () => {
    // Mixed corpus: prose, markdown syntax, HTML entities, unicode, emoji
    // (surrogate pairs), CJK — the alignment must never throw and always bound.
    const PIECES = [
      'plain words here',
      '**bold**',
      '*em*',
      '`code`',
      '[link](http://x)',
      '&amp;&lt;&gt;',
      'naïve café',
      '日本語のテキスト',
      '👩‍👩‍👧‍👧 🎉',
      '$$x^2$$',
      '#tag',
      '[[wikilink]]',
      '   ',
      '',
    ]

    function randomLine(rand: () => number): string {
      const n = Math.floor(rand() * 6)
      let out = ''
      for (let i = 0; i < n; i++) out += PIECES[Math.floor(rand() * PIECES.length)]
      return out
    }

    it('never throws and stays in [0, source.length] (2000 cases)', () => {
      const rand = prng(0xcafe01)
      for (let round = 0; round < 2000; round++) {
        const visible = randomLine(rand)
        const source = randomLine(rand)
        const k = Math.floor(rand() * (visible.length + 3)) - 1
        const out = alignWithinLine(visible, source, k)
        expect(Number.isInteger(out)).toBe(true)
        expect(out).toBeGreaterThanOrEqual(0)
        expect(out).toBeLessThanOrEqual(source.length)
      }
    })

    it('is monotone non-decreasing in visibleOffset (300 line pairs, full sweep)', () => {
      const rand = prng(0xcafe02)
      for (let round = 0; round < 300; round++) {
        const visible = randomLine(rand)
        const source = randomLine(rand)
        let last = -1
        for (let k = 0; k <= visible.length; k++) {
          const out = alignWithinLine(visible, source, k)
          expect(out).toBeGreaterThanOrEqual(last)
          last = out
        }
      }
    })

    it('is idempotent (identity) whenever visible === source (300 cases)', () => {
      const rand = prng(0xcafe03)
      for (let round = 0; round < 300; round++) {
        const line = randomLine(rand)
        const k = Math.floor(rand() * (line.length + 1))
        expect(alignWithinLine(line, line, k)).toBe(k)
      }
    })
  })
})

describe('lineStartOffset — ordinal glue: line index → seed offset', () => {
  it('locates line starts, counting \\n only (CRLF-faithful: \\r stays on its line)', () => {
    expect(lineStartOffset('a\nbb\nccc', 0)).toBe(0)
    expect(lineStartOffset('a\nbb\nccc', 1)).toBe(2)
    expect(lineStartOffset('a\nbb\nccc', 2)).toBe(5)
    expect(lineStartOffset('a\r\nb', 1)).toBe(3) // after the \r\n, never between
  })

  it('clamps overshoot and invalid indices', () => {
    expect(lineStartOffset('a\nb', 9)).toBe(3) // seed.length
    expect(lineStartOffset('a\nb', -1)).toBe(0)
    expect(lineStartOffset('a\nb', Number.NaN)).toBe(0)
    expect(lineStartOffset('', 0)).toBe(0)
  })
})

describe('caretFallback — the ladder’s last rungs (B3 step 5)', () => {
  const seed = 'line one\nline two'

  it('uses the resolved line start when available', () => {
    expect(caretFallback(seed, 9)).toBe(9)
    expect(caretFallback(seed, 0)).toBe(0)
  })

  it('falls back to end-of-seed when line resolution failed', () => {
    expect(caretFallback(seed, null)).toBe(seed.length)
  })

  it('clamps out-of-range offsets into [0, seed.length]', () => {
    expect(caretFallback(seed, -4)).toBe(0)
    expect(caretFallback(seed, 999)).toBe(seed.length)
    expect(caretFallback(seed, Number.NaN)).toBe(seed.length) // invalid ≈ failed resolution
  })
})
