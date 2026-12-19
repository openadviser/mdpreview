/**
 * End-to-end corpus test: render each fixture under test/corpus/ through the pure
 * renderToHTML() pipeline and assert the load-bearing substrings survive. This is the
 * integration smoke test that proves all module groups (core, gfm, obsidian, math,
 * highlight, frontmatter, assets) link together correctly.
 */
import { describe, it, expect } from 'vitest'
import { renderToHTML } from '../../src/core/pipeline'
import type { FlavorProfile, RenderRequest } from '../../src/bridge/host-contract'
import commonmarkMd from '../corpus/commonmark.md?raw'
import gfmMd from '../corpus/gfm.md?raw'
import obsidianMd from '../corpus/obsidian.md?raw'
import mathMd from '../corpus/math.md?raw'
import mermaidMd from '../corpus/mermaid.md?raw'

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
    renderToken: 'corpus-token',
    assetMap: {},
  }
}

describe('corpus — commonmark', () => {
  it('renders core CommonMark constructs', () => {
    const res = renderToHTML(makeReq(commonmarkMd))
    // Top-level blocks carry data-source-* attrs (v1.1 source map) — match by tag+text.
    expect(res.html).toMatch(/<h1[^>]*>CommonMark<\/h1>/)
    expect(res.html).toContain('<strong>bold</strong>')
    expect(res.html).toContain('<em>italic</em>')
    expect(res.html).toContain('<code>inline code</code>')
    expect(res.html).toMatch(/<blockquote[^>]*>/)
    expect(res.html).toMatch(/<ol[^>]*>/)
    expect(res.html).toMatch(/<ul[^>]*>/)
    expect(res.html).toContain('href="https://example.com"')
  })
})

describe('corpus — gfm', () => {
  it('renders tables, task lists, strikethrough, footnotes and autolinks', () => {
    const res = renderToHTML(makeReq(gfmMd))
    expect(res.html).toMatch(/<table[^>]*>/)
    expect(res.html).toContain('<th>Feature</th>')
    expect(res.html).toContain('type="checkbox"')
    expect(res.html).toContain('checked')
    expect(res.html).toContain('<s>struck through</s>')
    // footnote plugin emits footnote refs/blocks
    expect(res.html).toContain('footnote')
    expect(res.html).toContain('href="https://example.com"')
  })
})

describe('corpus — obsidian', () => {
  it('renders callouts, highlight, tags, wikilinks, embeds and hides comments', () => {
    const res = renderToHTML(makeReq(obsidianMd))
    // callout
    expect(res.html).toContain('class="callout callout-note"')
    expect(res.html).toContain('This is a callout body.')
    // highlight ==text==
    expect(res.html).toContain('<mark>highlighted text</mark>')
    // tags
    expect(res.html).toContain('class="tag"')
    expect(res.html).toContain('data-tag="project"')
    expect(res.html).toContain('data-tag="area/subarea"')
    // wikilinks
    expect(res.html).toContain('class="wikilink"')
    expect(res.html).toContain('data-href="Another Note"')
    expect(res.html).toContain('>Alias</a>')
    // image embed — rewritten to the asset scheme on the primary path
    expect(res.html).toContain('class="wikilink-embed"')
    expect(res.html).toContain('mdpreview-asset://corpus-token/')
    expect(res.assetRefs).toContain('img/diagram.png')
    // comments removed
    expect(res.html).not.toContain('this comment should be hidden')
    // frontmatter rendered as a properties panel
    expect(res.html).toContain('properties')
    expect(res.html).toContain('Obsidian Sample')
  })
})

describe('corpus — math + currency', () => {
  it('renders math but leaves currency as plain text', () => {
    const res = renderToHTML(makeReq(mathMd))
    expect(res.html).toContain('class="katex"')
    expect(res.html).toContain('katex-display')
    expect(res.stats.mathCount).toBeGreaterThanOrEqual(2)
    // currency guard: the literal "$5 ... $10" run survives intact, proving neither
    // `$` was consumed as a math delimiter (it would otherwise be replaced by a katex node).
    expect(res.html).toContain('it cost $5 and $10 at the store')
  })
})

describe('corpus — mermaid', () => {
  it('flags mermaid and emits a placeholder block', () => {
    const res = renderToHTML(makeReq(mermaidMd))
    expect(res.needsMermaid).toBe(true)
    expect(res.stats.mermaidCount).toBe(1)
    expect(res.html).toContain('class="mermaid"')
  })

  it('does not flag mermaid when the profile disables it', () => {
    const res = renderToHTML(makeReq(mermaidMd, { mermaid: false }))
    expect(res.needsMermaid).toBe(false)
    expect(res.stats.mermaidCount).toBe(0)
  })
})
