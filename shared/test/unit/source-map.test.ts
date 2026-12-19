import { describe, it, expect } from 'vitest'
import MarkdownIt from 'markdown-it'
import { renderToHTML } from '../../src/core/pipeline'
import { installSourceMap } from '../../src/core/source-map'
import { splitFrontmatter } from '../../src/frontmatter/properties'
import { stripSourceAttributes } from '../../src/bridge/viewer-entry'
import type { FlavorProfile, RenderRequest } from '../../src/bridge/host-contract'

const SUPERSET: FlavorProfile = {
  gfm: true,
  obsidian: true,
  math: true,
  mermaid: true,
  preset: 'smart-superset',
}

function makeReq(markdown: string, profile: Partial<FlavorProfile> = {}): RenderRequest {
  return {
    schemaVersion: 2,
    markdown,
    preRendered: null,
    inputTruncated: false,
    view: { interaction: 'reading', surface: 'rendered' },
    capabilities: { editing: false, export: false, webToolbar: true },
    documentRevision: 0,
    appearance: 'light',
    flavorProfile: { ...SUPERSET, ...profile },
    theme: { id: 'github', customCss: '' },
    settings: { frontmatter: 'table', mathDelimiters: ['$', '$$', '\\(', '\\[', '```math'] },
    mermaidTheme: 'default',
    renderToken: 'sourcemap-token1',
    assetMap: {},
  }
}

/** Shorthand: the two locked attrs for a `[start, end)` full-document range. */
function attrs(start: number, end: number): string {
  return `data-source-start="${start}" data-source-end="${end}"`
}

describe('source-map — frontmatter offset (the critical fixture)', () => {
  it('shifts body-relative maps to FULL-DOCUMENT lines via splitFrontmatter.bodyStartLine', () => {
    // Lines 0-2 are frontmatter; the heading is full-document line 3, the
    // paragraph line 5 (blank line 4 between them).
    const md = '---\ntitle: Hi\n---\n# Head\n\npara\n'
    const res = renderToHTML(makeReq(md))
    expect(res.html).toContain(`<h1 ${attrs(3, 4)}>`)
    expect(res.html).toContain(`<p ${attrs(5, 6)}>`)
  })

  it('is CRLF tolerant (frontmatter split + line counting)', () => {
    const res = renderToHTML(makeReq('---\r\ntitle: Hi\r\n---\r\n# Head\r\n'))
    expect(res.html).toContain(`<h1 ${attrs(3, 4)}>`)
  })

  it('reports bodyStartLine 0 whenever the body is the unchanged original', () => {
    expect(splitFrontmatter('# no frontmatter\n').bodyStartLine).toBe(0)
    // Malformed YAML leaves the body untouched — the offset must stay 0.
    expect(splitFrontmatter('---\nfoo: [unclosed\n---\nbody\n').bodyStartLine).toBe(0)
    // Non-mapping frontmatter is treated as no frontmatter (body unchanged).
    expect(splitFrontmatter('---\n- a\n---\nbody\n').bodyStartLine).toBe(0)
  })

  it('counts the frontmatter block lines exactly (incl. the empty-block form)', () => {
    expect(splitFrontmatter('---\ntitle: Hi\n---\n# B\n').bodyStartLine).toBe(3)
    expect(splitFrontmatter('---\n---\nbody\n').bodyStartLine).toBe(2)
    expect(splitFrontmatter('---\r\na: 1\r\nb: 2\r\n---\r\nbody\r\n').bodyStartLine).toBe(4)
  })

  it('gives the generated Properties panel NO source attrs', () => {
    const res = renderToHTML(makeReq('---\ntitle: Hi\n---\n# Head\n'))
    // The panel is prepended verbatim — its container tag carries no data-source-*.
    expect(res.html.startsWith('<div class="properties">')).toBe(true)
  })
})

describe('source-map — document boundaries', () => {
  it('maps the first block at BOF from line 0 (no frontmatter)', () => {
    const res = renderToHTML(makeReq('# First\n\nrest\n'))
    expect(res.html).toContain(`<h1 ${attrs(0, 1)}>`)
  })

  it('maps the last block at EOF identically with and without a trailing newline', () => {
    const withNl = renderToHTML(makeReq('one\n\ntwo\n'))
    const withoutNl = renderToHTML(makeReq('one\n\ntwo'))
    expect(withNl.html).toContain(`<p ${attrs(2, 3)}>`)
    expect(withoutNl.html).toContain(`<p ${attrs(2, 3)}>`)
  })

  it('keeps blank-line-separated paragraph ranges end-exclusive and non-overlapping', () => {
    const res = renderToHTML(makeReq('one\n\ntwo\n\nthree\n'))
    expect(res.html).toContain(`<p ${attrs(0, 1)}>one</p>`)
    expect(res.html).toContain(`<p ${attrs(2, 3)}>two</p>`)
    expect(res.html).toContain(`<p ${attrs(4, 5)}>three</p>`)
  })
})

describe('source-map — block types (top-level only, except list items)', () => {
  it('attributes only the TOP-LEVEL list container; nested <ul> carries no attrs', () => {
    const res = renderToHTML(makeReq('- a\n  - b\n'))
    expect(res.html).toContain(`<ul ${attrs(0, 2)}>`)
    // Exactly ONE <ul> carries source attrs — the nested CONTAINER does not
    // (P0.1 attributes the <li>s at every depth, not the nested list wrapper).
    expect(res.html.match(/<ul[^>]*data-source-start/g)).toHaveLength(1)
  })

  it('attributes an ordered list', () => {
    const res = renderToHTML(makeReq('1. a\n2. b\n'))
    expect(res.html).toContain(`<ol ${attrs(0, 2)}>`)
  })

  it('attributes a fence on its <pre> (incl. the closing fence line)', () => {
    const res = renderToHTML(makeReq('```js\ncode()\n```\n'))
    expect(res.html).toContain(`<pre ${attrs(0, 3)}>`)
  })

  it('attributes a Mermaid placeholder fence AFTER its class (detection prefix intact)', () => {
    const res = renderToHTML(makeReq('```mermaid\ngraph TD; A-->B;\n```\n'))
    expect(res.html).toContain(`<pre class="mermaid" ${attrs(0, 3)}>`)
    // The prefix-keyed detection still works with attrs present.
    expect(res.needsMermaid).toBe(true)
    expect(res.stats.mermaidCount).toBe(1)
  })

  it('attributes a table', () => {
    const res = renderToHTML(makeReq('| A |\n| - |\n| 1 |\n'))
    expect(res.html).toContain(`<table ${attrs(0, 3)}>`)
  })

  it('attributes a blockquote but NOT the paragraphs inside it', () => {
    const res = renderToHTML(makeReq('> quoted\n', { obsidian: false }))
    expect(res.html).toContain(`<blockquote ${attrs(0, 1)}>`)
    expect(res.html).toContain('<p>quoted</p>')
  })

  it('attributes an hr', () => {
    const res = renderToHTML(makeReq('a\n\n---\n\nb\n'))
    expect(res.html).toContain(`<hr ${attrs(2, 3)}>`)
  })
})

describe('source-map — list items (P0.1: any level, clamped ends)', () => {
  it('attributes every item of a flat tight bullet list per source line', () => {
    const res = renderToHTML(makeReq('- a\n- b\n- c\n'))
    expect(res.html).toContain(`<li ${attrs(0, 1)}>a</li>`)
    expect(res.html).toContain(`<li ${attrs(1, 2)}>b</li>`)
    expect(res.html).toContain(`<li ${attrs(2, 3)}>c</li>`)
  })

  it('attributes ordered list items', () => {
    const res = renderToHTML(makeReq('1. a\n2. b\n'))
    expect(res.html).toContain(`<li ${attrs(0, 1)}>a</li>`)
    expect(res.html).toContain(`<li ${attrs(1, 2)}>b</li>`)
  })

  it('attributes NESTED items at every depth; the outer item spans its sublist', () => {
    const res = renderToHTML(makeReq('- a\n  - b\n  - c\n- d\n'))
    // Outer item a owns lines [0,3) — its own line plus the whole sublist.
    expect(res.html).toContain(`<li ${attrs(0, 3)}>`)
    expect(res.html).toContain(`<li ${attrs(1, 2)}>b</li>`)
    expect(res.html).toContain(`<li ${attrs(2, 3)}>c</li>`)
    expect(res.html).toContain(`<li ${attrs(3, 4)}>d</li>`)
  })

  it('attributes items inside a blockquote (level > 0 all the way down)', () => {
    const res = renderToHTML(makeReq('> - a\n> - b\n', { obsidian: false }))
    expect(res.html).toContain(`<li ${attrs(0, 1)}>a</li>`)
    expect(res.html).toContain(`<li ${attrs(1, 2)}>b</li>`)
  })

  it('clamps the trailing blank separator out of LOOSE items (F5: no overshoot)', () => {
    // markdown-it maps these items [0,2)/[2,4)/[4,5) — the blank separator is
    // inside the item's raw map, and committing an edit with that range would
    // eat one blank line per commit (loose list silently collapses to tight).
    const res = renderToHTML(makeReq('- a\n\n- b\n\n- c\n'))
    expect(res.html).toContain(`${attrs(0, 1)}`)
    expect(res.html).toContain(`${attrs(2, 3)}`)
    expect(res.html).toContain(`${attrs(4, 5)}`)
    expect(res.html).not.toContain(`data-source-start="0" data-source-end="2"`)
  })

  it('clamps ALL trailing blanks off the last item before a following block', () => {
    // Raw map of item b is [1,4) — two blank lines of overshoot before `para`.
    const res = renderToHTML(makeReq('- a\n- b\n\n\npara\n'))
    expect(res.html).toContain(`<li ${attrs(1, 2)}>b</li>`)
  })

  it('keeps INTERIOR blank lines of a multi-paragraph loose item', () => {
    const res = renderToHTML(makeReq('- a\n\n  second\n\n- b\n'))
    // Item a spans [0,3): its text, the interior blank, the second paragraph.
    // Only the TRAILING separator blank (line 3) is clamped away.
    expect(res.html).toContain(`<li ${attrs(0, 3)}>`)
    expect(res.html).toContain(`<li ${attrs(4, 5)}>`)
  })

  it('applies the frontmatter offset to item ranges (full-document lines)', () => {
    const res = renderToHTML(makeReq('---\ntitle: Hi\n---\n- a\n- b\n'))
    expect(res.html).toContain(`<li ${attrs(3, 4)}>a</li>`)
    expect(res.html).toContain(`<li ${attrs(4, 5)}>b</li>`)
  })

  it('keeps a `>`-only separator line in blockquoted loose items (documented: not blank)', () => {
    // Inside a blockquote the separator line is `>` — NOT whitespace-only, so
    // the clamp keeps it; slicing `> - a\n>` re-renders to the same content.
    const res = renderToHTML(makeReq('> - a\n>\n> - b\n', { obsidian: false }))
    expect(res.html).toContain(`<li ${attrs(0, 2)}>`)
    expect(res.html).toContain(`<li ${attrs(2, 3)}>`)
  })

  it('attributes task-list items without disturbing the checkbox markup', () => {
    const res = renderToHTML(makeReq('- [ ] todo\n- [x] done\n'))
    expect(res.html).toContain(attrs(0, 1))
    expect(res.html).toContain(attrs(1, 2))
    expect(res.html).toContain('task-list-item')
    expect(res.html).toContain('type="checkbox"')
  })
})

/**
 * F5 property test (plan P0.1): for EVERY emitted list-item range, slicing the
 * source by `[start, end)` and re-rendering the slice yields the same item
 * content. Catches both overshoot (a trailing blank in the range would surface
 * as a "committing an unchanged item mutates the document" bug) and undershoot
 * (a truncated range would drop item content on re-render).
 */
describe('source-map — F5 property: list-item ranges round-trip', () => {
  /** Deterministic LCG — seeded so failures are reproducible. */
  function makeRng(seed: number): () => number {
    let s = seed >>> 0
    return () => {
      s = (Math.imul(s, 1664525) + 1013904223) >>> 0
      return s / 2 ** 32
    }
  }

  const WORDS = ['alpha', 'bravo', 'charlie', 'delta', 'echo', 'fox', 'golf', 'hotel']

  /** Random (possibly nested, possibly loose, bullet/ordered) list block. */
  function genList(rnd: () => number, depth: number): string[] {
    const ordered = rnd() < 0.3
    const loose = rnd() < 0.4
    const count = 1 + Math.floor(rnd() * 3)
    const lines: string[] = []
    for (let i = 0; i < count; i++) {
      const marker = ordered ? `${i + 1}. ` : '- '
      const indent = ' '.repeat(marker.length)
      const word = WORDS[Math.floor(rnd() * WORDS.length)]
      const text = rnd() < 0.2 ? `**${word}**` : rnd() < 0.2 ? `\`${word}\`` : word
      lines.push(marker + text)
      // Lazy continuation line (same paragraph).
      if (rnd() < 0.25) lines.push(indent + 'cont ' + word)
      // Second paragraph (forces a loose item, keeps an INTERIOR blank).
      if (loose && rnd() < 0.35) {
        lines.push('', indent + 'second ' + word)
      }
      // Nested sublist (indented under the item).
      if (depth < 2 && rnd() < 0.35) {
        lines.push(...genList(rnd, depth + 1).map((l) => (l === '' ? '' : indent + l)))
      }
      // Loose separator between items (and sometimes a trailing one — the
      // overshoot trap this property exists to catch).
      if (loose && (i < count - 1 || rnd() < 0.5)) lines.push('')
    }
    return lines
  }

  function genDoc(rnd: () => number): string {
    const lines: string[] = []
    if (rnd() < 0.3) lines.push('---', 'title: prop', '---')
    if (rnd() < 0.4) lines.push('lead paragraph', '')
    lines.push(...genList(rnd, 0))
    if (rnd() < 0.4) lines.push('', 'trailing paragraph')
    if (rnd() < 0.3) lines.push('', '')
    return lines.join('\n') + '\n'
  }

  /** innerHTML of the <li> whose opening tag starts at `openIdx` (renderer
   *  output is well-formed and entity-escaped, so tag-counting is exact). */
  function liInner(html: string, openIdx: number): string {
    const start = html.indexOf('>', openIdx) + 1
    const re = /<li[\s>]|<\/li>/g
    re.lastIndex = start
    let depth = 1
    for (let m = re.exec(html); m; m = re.exec(html)) {
      depth += m[0] === '</li>' ? -1 : 1
      if (depth === 0) return html.slice(start, m.index)
    }
    throw new Error('unbalanced <li> in renderer output')
  }

  /** Content identity modulo presentation: source attrs differ by construction
   *  (full-document vs slice-relative lines) and loose→tight re-rendering of a
   *  lone item only changes <p> wrapping, never content. */
  function normalize(inner: string): string {
    return inner
      .replace(/ data-source-start="\d+" data-source-end="\d+"/g, '')
      .replace(/<\/?p>/g, ' ')
      .replace(/\s+/g, ' ')
      .trim()
  }

  it('every emitted item range slices + re-renders to identical content (seeded corpus)', () => {
    const rnd = makeRng(0xf5f5f5)
    const openRe = /<li[^>]*? data-source-start="(\d+)" data-source-end="(\d+)"[^>]*>/g
    let itemsChecked = 0
    for (let doc = 0; doc < 120; doc++) {
      const markdown = genDoc(rnd)
      const lines = markdown.split('\n')
      const res = renderToHTML(makeReq(markdown))
      for (let m = openRe.exec(res.html); m; m = openRe.exec(res.html)) {
        const start = Number(m[1])
        const end = Number(m[2])
        const context = `doc #${doc} item [${start},${end})\n${JSON.stringify(markdown)}`
        // Range sanity: 0-based, end-exclusive, in bounds, non-empty.
        expect(start, context).toBeGreaterThanOrEqual(0)
        expect(end, context).toBeGreaterThan(start)
        expect(end, context).toBeLessThanOrEqual(lines.length)
        const slice = lines.slice(start, end)
        // No overshoot: the range never ends on a blank separator line, so an
        // identity commit can never eat a blank line (loose stays loose).
        expect(slice[slice.length - 1].trim(), context).not.toBe('')
        // Round-trip: dedent by the item's own indentation (a nested slice like
        // '  - b' would otherwise re-render as an indented code block) and
        // compare the first re-rendered item's content with the original.
        const dedent = /^ */.exec(slice[0])![0].length
        const dedented = slice.map((l) => l.slice(Math.min(dedent, /^ */.exec(l)![0].length)))
        const rerender = renderToHTML(makeReq(dedented.join('\n') + '\n'))
        const reOpen = rerender.html.search(/<li[\s>]/)
        expect(reOpen, context).toBeGreaterThanOrEqual(0)
        expect(normalize(liInner(rerender.html, reOpen)), context).toBe(
          normalize(liInner(res.html, m.index)),
        )
        itemsChecked++
      }
    }
    // The generator must actually exercise the property (guards against a
    // regex/generator drift silently checking nothing).
    expect(itemsChecked).toBeGreaterThan(200)
  })
})

describe('source-map — robustness', () => {
  it('skips tokens with a null map gracefully (no attrs, no throw)', () => {
    const md = new MarkdownIt({ html: false })
    // A rule BEFORE source_map nulls every map — simulates transformed tokens.
    md.core.ruler.push('null_maps', (state) => {
      for (const token of state.tokens) token.map = null
    })
    installSourceMap(md)
    let html = ''
    expect(() => {
      html = md.render('# hi\n\n```\nx\n```\n')
    }).not.toThrow()
    expect(html).toContain('<h1>hi</h1>')
    expect(html).not.toContain('data-source-')
  })

  it('treats a missing/invalid env offset as 0', () => {
    const md = new MarkdownIt({ html: false })
    installSourceMap(md)
    expect(md.render('para\n')).toContain(`<p ${attrs(0, 1)}>`)
    expect(md.render('para\n', { sourceLineOffset: -2 })).toContain(`<p ${attrs(0, 1)}>`)
    expect(md.render('para\n', { sourceLineOffset: 'x' })).toContain(`<p ${attrs(0, 1)}>`)
  })

  it('stripSourceAttributes (export path) removes every emitted attr', () => {
    const res = renderToHTML(makeReq('---\nt: 1\n---\n# H\n\n- a\n\n```js\nx\n```\n\n> q\n'))
    expect(res.html).toContain('data-source-start')
    const stripped = stripSourceAttributes(res.html)
    expect(stripped).not.toContain('data-source-')
    // Content and non-source attrs survive.
    expect(stripped).toContain('<h1>H</h1>')
  })
})
