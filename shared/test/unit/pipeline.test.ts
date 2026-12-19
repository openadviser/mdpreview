import { describe, it, expect } from 'vitest'
import { renderToHTML } from '../../src/core/pipeline'
import { MERMAID_CAPS } from '../../src/core/markdownit'
import type { FlavorProfile, RenderRequest } from '../../src/bridge/host-contract'

const GFM_PROFILE: FlavorProfile = {
  gfm: true,
  obsidian: false,
  math: false,
  mermaid: false,
  preset: 'github-like',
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
    flavorProfile: { ...GFM_PROFILE, ...profile },
    theme: { id: 'github', customCss: '' },
    settings: { frontmatter: 'table', mathDelimiters: ['$', '$$', '\\(', '\\[', '```math'] },
    mermaidTheme: 'default',
    renderToken: 'test-token',
    assetMap: {},
  }
}

describe('renderToHTML — CommonMark + GFM smoke', () => {
  it('renders CommonMark headings, emphasis and lists', () => {
    const res = renderToHTML(makeReq('# Title\n\nHello **world** and _you_.\n\n- one\n- two\n'))
    // Top-level blocks carry data-source-* attrs (v1.1 source map) — match by tag+text.
    expect(res.html).toMatch(/<h1[^>]*>Title<\/h1>/)
    expect(res.html).toContain('<strong>world</strong>')
    expect(res.html).toContain('<em>you</em>')
    // List items carry data-source-* at every depth since v1.2 P0.1 — match by tag+text.
    expect(res.html).toMatch(/<li[^>]*>one<\/li>/)
    expect(res.html).toMatch(/<li[^>]*>two<\/li>/)
  })

  it('renders GFM tables', () => {
    const md = ['| A | B |', '| - | - |', '| 1 | 2 |'].join('\n')
    const res = renderToHTML(makeReq(md))
    expect(res.html).toMatch(/<table[^>]*>/)
    expect(res.html).toContain('<th>A</th>')
    expect(res.html).toContain('<td>1</td>')
  })

  it('renders GFM strikethrough and task lists', () => {
    const res = renderToHTML(makeReq('~~gone~~\n\n- [x] done\n- [ ] todo\n'))
    expect(res.html).toContain('<s>gone</s>')
    expect(res.html).toContain('type="checkbox"')
    expect(res.html).toContain('checked')
  })

  it('linkifies bare URLs', () => {
    const res = renderToHTML(makeReq('see https://example.com now'))
    expect(res.html).toContain('href="https://example.com"')
  })

  it('escapes raw HTML (html:false — never executed)', () => {
    const res = renderToHTML(makeReq('a <script>alert(1)</script> b\n'))
    expect(res.html).not.toContain('<script>')
    expect(res.html).toContain('&lt;script&gt;')
  })

  it('produces a source view and stats', () => {
    const md = '# Hi\n\ntext\n'
    const res = renderToHTML(makeReq(md))
    expect(res.sourceHtml.length).toBeGreaterThan(0)
    expect(res.stats.bytes).toBe(new TextEncoder().encode(md).length)
    expect(res.stats.renderMs).toBeGreaterThanOrEqual(0)
    expect(res.stats.truncated).toBe(false)
    expect(res.mermaidTheme).toBe('default')
  })

  it('mirrors the host truncation signal into stats.truncated', () => {
    const truncated = makeReq('# Hi\n')
    truncated.inputTruncated = true
    expect(renderToHTML(truncated).stats.truncated).toBe(true)
    expect(renderToHTML(makeReq('# Hi\n')).stats.truncated).toBe(false)
  })

  it('renders the source view from the ORIGINAL markdown, including frontmatter (R12)', () => {
    const md = '---\nmyfmkey: hello\n---\n\n# Body\n'
    const res = renderToHTML(makeReq(md))
    // Source view is source-faithful: the frontmatter block and its delimiters survive.
    expect(res.sourceHtml).toContain('myfmkey')
    expect(res.sourceHtml).toContain('---')
    expect(res.sourceHtml).toContain('Body')
  })

  it('wires assetMap data URIs into the rewritten preview HTML (R9)', () => {
    const req = makeReq('![logo](img/logo.png)')
    req.assetMap = { 'img/logo.png': 'data:image/png;base64,AAAA' }
    const res = renderToHTML(req)
    expect(res.html).toContain('src="data:image/png;base64,AAAA"')
    expect(res.assetRefs).toContain('img/logo.png')
  })

  it('flags Mermaid fences only when the profile enables Mermaid', () => {
    const md = '```mermaid\ngraph TD; A-->B;\n```\n'

    const off = renderToHTML(makeReq(md, { mermaid: false }))
    expect(off.needsMermaid).toBe(false)
    expect(off.stats.mermaidCount).toBe(0)

    const on = renderToHTML(makeReq(md, { mermaid: true }))
    expect(on.needsMermaid).toBe(true)
    expect(on.stats.mermaidCount).toBe(1)
    // Prefix match: the source-map rule appends data-source-* after the class.
    expect(on.html).toContain('<pre class="mermaid"')
    expect(on.html).toContain('graph TD; A--&gt;B;')
  })

  it('renders the Properties panel in raw mode from the original frontmatter (F1)', () => {
    const req = makeReq('---\ntitle: Hi\nweird:   spaced\n---\n# Body\n')
    req.settings.frontmatter = 'raw'
    const res = renderToHTML(req)
    // raw mode shows the verbatim YAML block (source-faithful spacing), not a table.
    expect(res.html).toContain('properties-raw')
    expect(res.html).toContain('class="language-yaml"')
    expect(res.html).toContain('weird:   spaced')
    expect(res.html).not.toContain('properties-table')
    // The body still renders after the panel.
    expect(res.html).toMatch(/<h1[^>]*>Body<\/h1>/)
  })

  it('renders the Properties panel as a table in table mode (F1 regression)', () => {
    const req = makeReq('---\ntitle: Hi\n---\n# Body\n')
    req.settings.frontmatter = 'table'
    const res = renderToHTML(req)
    expect(res.html).toContain('properties-table')
    expect(res.html).not.toContain('properties-raw')
  })
})

describe('renderToHTML — Mermaid count/size caps (F4)', () => {
  it('caps the number of Mermaid placeholders per document; extras become escaped code', () => {
    const fences = Array.from(
      { length: MERMAID_CAPS.maxDiagrams + 10 },
      (_, i) => '```mermaid\ngraph TD; A' + i + '-->B' + i + ';\n```',
    ).join('\n\n')
    const res = renderToHTML(makeReq(fences, { mermaid: true }))
    // Only the capped number survive as Mermaid nodes.
    expect(res.stats.mermaidCount).toBe(MERMAID_CAPS.maxDiagrams)
    expect((res.html.match(/<pre class="mermaid"[^>]*>/g) ?? []).length).toBe(MERMAID_CAPS.maxDiagrams)
    // The over-cap fences degrade to ordinary (escaped) code blocks, not Mermaid.
    expect(res.html).toContain('<code')
  })

  it('degrades an oversized Mermaid diagram to escaped code, not a Mermaid node', () => {
    const huge = '```mermaid\n' + 'A-->B\n'.repeat(MERMAID_CAPS.maxSourceChars) + '```\n'
    const res = renderToHTML(makeReq(huge, { mermaid: true }))
    expect(res.needsMermaid).toBe(false)
    expect(res.stats.mermaidCount).toBe(0)
    expect(res.html).not.toContain('<pre class="mermaid">')
  })

  it('keeps a normal-sized diagram as a Mermaid node', () => {
    const res = renderToHTML(makeReq('```mermaid\ngraph TD; A-->B;\n```\n', { mermaid: true }))
    expect(res.stats.mermaidCount).toBe(1)
  })
})

describe('renderToHTML — GFM flag gates the GFM feature group', () => {
  const TABLE = ['| A | B |', '| - | - |', '| 1 | 2 |'].join('\n') + '\n'
  const STRIKE = '~~gone~~\n'
  const BARE_URL = 'see https://example.com and www.example.org now\n'
  const TASKS = '- [x] done\n- [ ] todo\n'
  const FOOTNOTE = 'text[^1]\n\n[^1]: note\n'

  const gfmOff: Record<string, Partial<FlavorProfile>> = {
    'GFM toggle off': { gfm: false },
    'CommonMark Strict': { gfm: false, obsidian: false, math: false, mermaid: false, preset: 'commonmark-strict' },
    'GFM off, Obsidian on': { gfm: false, obsidian: true },
  }

  it('renders tables, strikethrough, linkify, task lists and footnotes with GFM on', () => {
    expect(renderToHTML(makeReq(TABLE)).html).toMatch(/<table[^>]*>/)
    expect(renderToHTML(makeReq(STRIKE)).html).toContain('<s>gone</s>')
    const links = renderToHTML(makeReq(BARE_URL)).html
    expect(links).toContain('href="https://example.com"')
    expect(links).toContain('href="http://www.example.org"')
    expect(renderToHTML(makeReq(TASKS)).html).toContain('type="checkbox"')
    expect(renderToHTML(makeReq(FOOTNOTE)).html).toContain('class="footnote-ref"')
  })

  for (const [label, profile] of Object.entries(gfmOff)) {
    it(`renders plain CommonMark with ${label}`, () => {
      const table = renderToHTML(makeReq(TABLE, profile)).html
      expect(table).not.toContain('<table')
      expect(table).toMatch(/<p[^>]*>\| A \| B \|/)

      const strike = renderToHTML(makeReq(STRIKE, profile)).html
      expect(strike).not.toContain('<s>')
      expect(strike).toContain('~~gone~~')

      const links = renderToHTML(makeReq(BARE_URL, profile)).html
      expect(links).not.toContain('<a ')
      expect(links).toContain('https://example.com')

      const tasks = renderToHTML(makeReq(TASKS, profile)).html
      expect(tasks).not.toContain('type="checkbox"')
      expect(tasks).toMatch(/<li[^>]*>\[x\] done<\/li>/)

      const footnote = renderToHTML(makeReq(FOOTNOTE, profile)).html
      expect(footnote).not.toContain('footnote')
    })
  }

  it('keeps CommonMark autolinks (<https://…>) with GFM off', () => {
    const res = renderToHTML(makeReq('<https://example.com>\n', { gfm: false }))
    expect(res.html).toContain('href="https://example.com"')
  })

  it('does not leak GFM state between renders that alternate the flag', () => {
    expect(renderToHTML(makeReq(STRIKE, { gfm: false })).html).not.toContain('<s>')
    expect(renderToHTML(makeReq(STRIKE, { gfm: true })).html).toContain('<s>gone</s>')
    expect(renderToHTML(makeReq(STRIKE, { gfm: false })).html).not.toContain('<s>')
  })
})
