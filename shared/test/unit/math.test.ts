import { describe, it, expect } from 'vitest'
import MarkdownItParser, { type MarkdownIt } from 'markdown-it'
import { applyMath, isMathOpen } from '../../src/math/katex-prerender'
import type { RenderSettings } from '../../src/bridge/host-contract'

const FULL_DELIMITERS = ['$', '$$', '\\(', '\\[', '```math']

function makeMd(delimiters: string[] = FULL_DELIMITERS): MarkdownIt {
  const settings: RenderSettings = { frontmatter: 'hidden', mathDelimiters: delimiters }
  const md = new MarkdownItParser({ html: false, linkify: true, typographer: false })
  applyMath(md, settings)
  return md
}

describe('isMathOpen (currency guard)', () => {
  it('does not open on a price pattern ($5, $10)', () => {
    const line = 'it cost $5 and $10'
    expect(isMathOpen(line, line.indexOf('$5'))).toBe(false)
    expect(isMathOpen(line, line.indexOf('$10'))).toBe(false)
  })

  it('opens on a plausible inline TeX span', () => {
    expect(isMathOpen('$x^2$', 0)).toBe(true)
    expect(isMathOpen('see $a+b$ here', 4)).toBe(true)
  })

  it('does not open when escaped (\\$)', () => {
    // 'a \$x$ here' — the first `$` (index 3) is backslash-escaped.
    expect(isMathOpen('a \\$x$ here', 3)).toBe(false)
  })

  it('does not open when unmatched on the line', () => {
    expect(isMathOpen('a $x is cool', 2)).toBe(false)
  })

  it('does not open on whitespace-adjacent delimiters', () => {
    expect(isMathOpen('a $ x$', 2)).toBe(false) // space after opener
    expect(isMathOpen('$x $', 0)).toBe(false) // space before closer
  })

  it('does not open on a lone / trailing $', () => {
    expect(isMathOpen('total $', 6)).toBe(false)
  })

  it('treats $$ as not a single-$ opener', () => {
    expect(isMathOpen('$$x$$', 0)).toBe(false)
  })
})

describe('applyMath rendering', () => {
  it('renders inline $…$ as KaTeX', () => {
    const out = makeMd().render('mass is $x^2$ today')
    expect(out).toContain('class="katex"')
    expect(out).not.toContain('katex-display')
  })

  it('leaves currency text untouched ($5 and $10 stay text)', () => {
    const out = makeMd().render('it cost $5 and $10')
    expect(out).not.toContain('katex')
    expect(out).toContain('$5')
    expect(out).toContain('$10')
  })

  it('renders $$…$$ block math in display mode', () => {
    const out = makeMd().render('$$\\int_0^1 x\\,dx$$')
    expect(out).toContain('katex-display')
  })

  it('renders inline $$…$$ on a line as display math', () => {
    const out = makeMd().render('before $$a+b$$ after')
    expect(out).toContain('katex-display')
    expect(out).toContain('before')
    expect(out).toContain('after')
  })

  it('renders \\(…\\) as inline math', () => {
    const out = makeMd().render('value \\(a+b\\) here')
    expect(out).toContain('class="katex"')
    expect(out).not.toContain('katex-display')
  })

  it('renders \\[…\\] as display math', () => {
    const out = makeMd().render('x \\[a+b\\] y')
    expect(out).toContain('katex-display')
  })

  it('renders a ```math fenced block in display mode', () => {
    const out = makeMd().render('```math\n\\frac{1}{2}\n```')
    expect(out).toContain('katex-display')
    expect(out).not.toContain('<code')
  })

  it('respects escaped \\$ (no math, dollar preserved)', () => {
    const out = makeMd().render('cost \\$5 today')
    expect(out).not.toContain('katex')
    expect(out).toContain('$5')
  })

  it('only wires up enabled delimiters', () => {
    const out = makeMd(['$$']).render('inline $x^2$ stays text')
    expect(out).not.toContain('katex')
    expect(out).toContain('$x^2$')
  })

  it('guards macro-expansion bombs (no throw, bounded output)', () => {
    const bomb = '$$\\newcommand{\\boom}{\\boom\\boom}\\boom$$'
    let out = ''
    const start = Date.now()
    expect(() => {
      out = makeMd().render(bomb)
    }).not.toThrow()
    expect(Date.now() - start).toBeLessThan(3000)
    expect(typeof out).toBe('string')
    expect(out.length).toBeLessThan(200_000)
  })

  it('does not throw on invalid TeX (throwOnError:false)', () => {
    expect(() => makeMd().render('$\\frac{1}{$')).not.toThrow()
    expect(() => makeMd().render('$$\\begin{matrix}$$')).not.toThrow()
  })

  it('emits prefixed KaTeX classes that cannot collide with the Obsidian .tag pill', () => {
    // base.css styles `.tag` as an Obsidian tag pill and caretmap treats a `tag`
    // class token as an atomic decoration; equation tags must not carry it.
    const out = makeMd().render('$$x = 1 \\tag{1}$$')
    expect(out).toContain('class="katex-tag"')
    expect(out).toContain('class="katex-base"')
    const classTokens = (out.match(/class="([^"]*)"/g) ?? []).flatMap((attr) =>
      attr.slice('class="'.length, -1).split(/\s+/),
    )
    expect(classTokens).not.toContain('tag')
  })
})

describe('adversarial CPU caps (R18)', () => {
  it('caps oversized TeX source with a styled fallback (no KaTeX run, no hang)', () => {
    const huge = '$$' + 'x+'.repeat(8000) + '$$' // ~16k chars of source
    let out = ''
    const start = Date.now()
    expect(() => {
      out = makeMd().render(huge)
    }).not.toThrow()
    expect(Date.now() - start).toBeLessThan(2000)
    expect(out).toContain('katex-error')
    expect(out).not.toContain('class="katex"') // the real KaTeX render never ran
  })

  it('leaves an over-long inline $…$ span as plain text', () => {
    const long = '$' + 'a'.repeat(2000) + '$'
    const out = makeMd().render('x ' + long + ' y')
    expect(out).not.toContain('class="katex"')
    expect(out).toContain('a'.repeat(2000)) // literal content survives as text
  })

  it('leaves an over-long inline \\(…\\) span as plain text', () => {
    const long = '\\(' + 'b'.repeat(2000) + '\\)'
    const out = makeMd().render('see ' + long + ' end')
    expect(out).not.toContain('class="katex"')
    expect(out).toContain('b'.repeat(2000))
  })
})

describe('F2 — bounded delimiter scan window (no O(n²))', () => {
  // Each of these is a line/doc of unmatched openers: the OLD code rescanned to
  // end-of-line per opener (O(n²)); the bounded window keeps every opener O(1).
  function timed(render: () => string): { out: string; ms: number } {
    const start = Date.now()
    const out = render()
    return { out, ms: Date.now() - start }
  }

  it('accepts a paired closer starting at the last position in the scan window', () => {
    const md = makeMd()
    const span = (length: number) => '\\(x' + ' '.repeat(length - 1) + '\\)'
    expect(md.renderInline(span(999))).toContain('class="katex"')
    expect(md.renderInline(span(1000))).not.toContain('class="katex"')
  })

  it('handles a long line of unmatched \\( openers fast', () => {
    const md = makeMd()
    const { out, ms } = timed(() => md.render('\\('.repeat(20_000)))
    expect(ms).toBeLessThan(1000)
    expect(out).not.toContain('class="katex"')
  })

  it('handles a long line of unmatched \\[ openers fast', () => {
    const md = makeMd()
    const { out, ms } = timed(() => md.render('\\['.repeat(20_000)))
    expect(ms).toBeLessThan(1000)
    expect(out).not.toContain('katex-display')
  })

  it('handles a single huge unmatched $ span fast (left as text)', () => {
    const md = makeMd()
    const { out, ms } = timed(() => md.render('$' + 'a'.repeat(200_000)))
    expect(ms).toBeLessThan(1000)
    expect(out).not.toContain('class="katex"')
  })

  it('bounds an unterminated $$ block spanning many lines', () => {
    const md = makeMd()
    const { out, ms } = timed(() => md.render('$$\n' + 'x\n'.repeat(60_000)))
    expect(ms).toBeLessThan(1000)
    // No closing fence within the line/char budget ⇒ never a display-math block.
    expect(out).not.toContain('katex-display')
  })

  it('still renders a valid span that begins after many unmatched openers', () => {
    const out = makeMd().render('\\('.repeat(50) + ' then $x^2$ here')
    expect(out).toContain('class="katex"')
  })

  it('degrades a very long single line opening with $$ (and containing \\[) without unbounded work (H1)', () => {
    const md = makeMd()
    // A single huge line that BEGINS with `$$` and also embeds a `\[` opener. The block
    // rule must reject it on the opener-line char budget — from positions, before any
    // full-line slice/indexOf — so it does bounded work and never becomes display math.
    const line = '$$' + 'x'.repeat(200_000) + '\\[' + 'y'.repeat(200_000)
    const start = Date.now()
    let out = ''
    expect(() => {
      out = md.render(line)
    }).not.toThrow()
    expect(Date.now() - start).toBeLessThan(1500)
    // Degrades (rendered as text) — no display/inline KaTeX block was produced.
    expect(out).not.toContain('katex-display')
    expect(out).not.toContain('class="katex"')
  })
})
