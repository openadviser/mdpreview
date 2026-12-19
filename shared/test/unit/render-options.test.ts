/**
 * P0.6 (M2) — lazy `sourceHtml`. `renderToHTML(req, opts?)` gains a JS-API-only
 * `{ source?: boolean }` second arg (default true): apply-cycle renders with a
 * HIDDEN source pane skip the full-document `renderSource` + hljs pass entirely
 * and return `sourceHtml: ''` (still a string — RenderResult validators and the
 * v2 contract are untouched; SCHEMA_VERSION stays 2, RenderRequest unchanged).
 */
import { describe, it, expect } from 'vitest'
import { renderToHTML } from '../../src/core/pipeline'
import { renderToHTML as entryRenderToHTML } from '../../src/bridge/renderer-entry'
import type { FlavorProfile, RenderRequest, RenderResult } from '../../src/bridge/host-contract'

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
    view: { interaction: 'editing', surface: 'rendered' },
    capabilities: { editing: true, export: false, webToolbar: true },
    documentRevision: 0,
    appearance: 'light',
    flavorProfile: { ...SUPERSET, ...profile },
    theme: { id: 'github', customCss: '' },
    settings: { frontmatter: 'table', mathDelimiters: ['$', '$$', '\\(', '\\[', '```math'] },
    mermaidTheme: 'default',
    renderToken: 'renderopts-token1',
    assetMap: {},
  }
}

const DOC = '---\nt: 1\n---\n# H\n\npara **b**\n\n```js\nconst x = 1\n```\n\n- a\n- b\n'

/** Everything except sourceHtml and the timing stat must be opts-independent. */
function comparable(r: RenderResult): Omit<RenderResult, 'sourceHtml' | 'stats'> & {
  stats: Omit<RenderResult['stats'], 'renderMs'>
} {
  const { sourceHtml: _s, stats, ...rest } = r
  const { renderMs: _t, ...restStats } = stats
  return { ...rest, stats: restStats }
}

describe('renderToHTML options (P0.6 lazy sourceHtml)', () => {
  it('defaults to rendering the source view (no opts / empty opts / source:true)', () => {
    expect(renderToHTML(makeReq(DOC)).sourceHtml).not.toBe('')
    expect(renderToHTML(makeReq(DOC), {}).sourceHtml).not.toBe('')
    const explicit = renderToHTML(makeReq(DOC), { source: true })
    expect(explicit.sourceHtml).toBe(renderToHTML(makeReq(DOC)).sourceHtml)
  })

  it('source:false yields sourceHtml === "" — still a string, validator-shaped', () => {
    const res = renderToHTML(makeReq(DOC), { source: false })
    // The viewer's isValidRenderResult only requires `typeof sourceHtml === 'string'`;
    // '' is the "keep previous source pane DOM + mark stale" sentinel.
    expect(res.sourceHtml).toBe('')
    expect(typeof res.sourceHtml).toBe('string')
  })

  it('source:false changes NOTHING but sourceHtml (html, stats, mermaid, assets)', () => {
    const full = renderToHTML(makeReq(DOC))
    const lazy = renderToHTML(makeReq(DOC), { source: false })
    expect(comparable(lazy)).toEqual(comparable(full))
    // Belt and suspenders on the load-bearing fields.
    expect(lazy.html).toBe(full.html)
    expect(lazy.needsMermaid).toBe(full.needsMermaid)
    expect(lazy.stats.bytes).toBe(full.stats.bytes)
  })

  it('mermaid docs keep placeholder detection intact under source:false', () => {
    const res = renderToHTML(makeReq('```mermaid\ngraph TD; A-->B;\n```\n'), { source: false })
    expect(res.needsMermaid).toBe(true)
    expect(res.stats.mermaidCount).toBe(1)
    expect(res.sourceHtml).toBe('')
  })

  it('the renderer-entry re-export threads the option through (global surface)', () => {
    // The webview calls `mdpreviewRenderer.renderToHTML(req, {source:false})` —
    // the entry re-exports the SAME function, so the option must survive.
    expect(entryRenderToHTML(makeReq(DOC), { source: false }).sourceHtml).toBe('')
    expect(entryRenderToHTML(makeReq(DOC)).sourceHtml).not.toBe('')
  })
})

describe('renderToHTML bench baseline (plan acceptance: P0.6 cost recorded)', () => {
  it('records renderToHTML cost with/without the source pass @ ~100 KB', () => {
    // ~100 KB corpus that exercises the expensive paths: hljs fences (both the
    // preview highlighter AND the renderSource pass), lists, tables, emphasis.
    const chunk = [
      '## Section',
      '',
      'Some *prose* with **bold**, `code`, and a [link](https://example.com).',
      '',
      '```js',
      'function demo(n) {',
      '  return Array.from({ length: n }, (_, i) => i * 2)',
      '}',
      '```',
      '',
      '- item one',
      '- item two',
      '  - nested',
      '',
      '| A | B |',
      '| - | - |',
      '| 1 | 2 |',
      '',
    ].join('\n')
    let corpus = ''
    while (corpus.length < 100_000) corpus += chunk
    const req = makeReq(corpus)

    // Warm-up (module-level lazy init, JIT) so the recorded numbers are honest.
    renderToHTML(req)
    const time = (opts?: { source?: boolean }): number => {
      const runs = 3
      const t0 = performance.now()
      for (let i = 0; i < runs; i++) renderToHTML(req, opts)
      return (performance.now() - t0) / runs
    }
    const fullMs = time()
    const lazyMs = time({ source: false })
    // Recorded, not asserted — timings are machine/load dependent; the plan
    // only requires the baseline to be CAPTURED with this step.
    console.info(
      `[bench P0.6] renderToHTML @ ${(corpus.length / 1024).toFixed(0)} KB: ` +
        `full=${fullMs.toFixed(1)}ms lazy(source:false)=${lazyMs.toFixed(1)}ms ` +
        `(source pass ≈ ${(fullMs - lazyMs).toFixed(1)}ms)`,
    )
    expect(renderToHTML(req, { source: false }).sourceHtml).toBe('')
    expect(renderToHTML(req).sourceHtml).not.toBe('')
  })
})
