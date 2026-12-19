import { describe, it, expect } from 'vitest'
import {
  validateRenderRequest,
  mermaidRunIsCurrent,
  mermaidDomAction,
} from '../../src/bridge/viewer-entry'
import type { RenderRequest, RenderResult } from '../../src/bridge/host-contract'

/** A 17-char token in the locked `/^[a-z0-9-]{16,128}$/` charset. */
const VALID_TOKEN = 'render-token-0001'

function validResult(over: Partial<RenderResult> = {}): RenderResult {
  return {
    html: '<p>x</p>',
    sourceHtml: '<pre>x</pre>',
    needsMermaid: false,
    mermaidTheme: 'default',
    properties: {},
    stats: { renderMs: 1, bytes: 2, truncated: false, mathCount: 0, mermaidCount: 0 },
    assetRefs: [],
    ...over,
  }
}

function validReq(over: Partial<RenderRequest> = {}): RenderRequest {
  return {
    schemaVersion: 2,
    markdown: '# hi',
    preRendered: null,
    inputTruncated: false,
    view: { interaction: 'reading', surface: 'rendered' },
    capabilities: { editing: false, export: false, webToolbar: true },
    documentRevision: 0,
    appearance: 'light',
    flavorProfile: {
      gfm: true,
      obsidian: true,
      math: true,
      mermaid: true,
      preset: 'smart-superset',
    },
    theme: { id: 'github', customCss: '' },
    settings: { frontmatter: 'table', mathDelimiters: ['$', '$$', '\\(', '\\[', '```math'] },
    mermaidTheme: 'default',
    renderToken: VALID_TOKEN,
    assetMap: {},
    ...over,
  }
}

describe('validateRenderRequest — baseline', () => {
  it('accepts a fully-formed request', () => {
    expect(validateRenderRequest(validReq())).toBeNull()
  })

  it('accepts a valid Path-B preRendered payload without markdown', () => {
    const req = validReq({ preRendered: validResult() })
    delete (req as { markdown?: string }).markdown
    expect(validateRenderRequest(req)).toBeNull()
  })

  it('rejects non-objects and bad enums', () => {
    expect(validateRenderRequest(null)).toBe('request is not an object')
    expect(validateRenderRequest(validReq({ appearance: 'sepia' as never }))).toMatch(
      /invalid appearance/,
    )
  })
})

describe('validateRenderRequest — view (v2)', () => {
  it('accepts all four interaction x surface combinations (with capability)', () => {
    for (const interaction of ['reading', 'editing'] as const) {
      for (const surface of ['rendered', 'source'] as const) {
        const req = validReq({
          view: { interaction, surface },
          capabilities: { editing: true, export: false, webToolbar: true },
        })
        expect(validateRenderRequest(req)).toBeNull()
      }
    }
  })

  it('rejects a missing / non-object / v1-style view', () => {
    const noView = validReq()
    delete (noView as { view?: unknown }).view
    expect(validateRenderRequest(noView)).toBe('invalid view')
    expect(validateRenderRequest(validReq({ view: 'preview' as never }))).toBe('invalid view')
  })

  it('rejects an unknown interaction or surface', () => {
    expect(
      validateRenderRequest(validReq({ view: { interaction: 'browsing', surface: 'rendered' } as never })),
    ).toBe('invalid view')
    expect(
      validateRenderRequest(validReq({ view: { interaction: 'reading', surface: 'preview' } as never })),
    ).toBe('invalid view')
  })

  it('rejects a view missing either enum', () => {
    expect(validateRenderRequest(validReq({ view: { interaction: 'reading' } as never }))).toBe(
      'invalid view',
    )
    expect(validateRenderRequest(validReq({ view: { surface: 'source' } as never }))).toBe(
      'invalid view',
    )
  })
})

describe('validateRenderRequest — capabilities (v2)', () => {
  it('rejects missing / non-object capabilities', () => {
    const noCaps = validReq()
    delete (noCaps as { capabilities?: unknown }).capabilities
    expect(validateRenderRequest(noCaps)).toBe('invalid capabilities')
  })

  it('rejects capabilities with a missing or non-boolean flag', () => {
    expect(
      validateRenderRequest(validReq({ capabilities: { editing: false, export: false } as never })),
    ).toBe('invalid capabilities')
    expect(
      validateRenderRequest(
        validReq({ capabilities: { editing: 'yes', export: false, webToolbar: true } as never }),
      ),
    ).toBe('invalid capabilities')
  })
})

describe('validateRenderRequest — documentRevision (v2)', () => {
  it('accepts zero and positive safe integers', () => {
    expect(validateRenderRequest(validReq({ documentRevision: 0 }))).toBeNull()
    expect(validateRenderRequest(validReq({ documentRevision: 41 }))).toBeNull()
    expect(
      validateRenderRequest(validReq({ documentRevision: Number.MAX_SAFE_INTEGER })),
    ).toBeNull()
  })

  it('rejects negative, fractional, unsafe, and non-number revisions', () => {
    expect(validateRenderRequest(validReq({ documentRevision: -1 }))).toBe(
      'invalid documentRevision',
    )
    expect(validateRenderRequest(validReq({ documentRevision: 1.5 }))).toBe(
      'invalid documentRevision',
    )
    expect(validateRenderRequest(validReq({ documentRevision: Number.MAX_SAFE_INTEGER + 1 }))).toBe(
      'invalid documentRevision',
    )
    expect(validateRenderRequest(validReq({ documentRevision: '0' as never }))).toBe(
      'invalid documentRevision',
    )
    const missing = validReq()
    delete (missing as { documentRevision?: unknown }).documentRevision
    expect(validateRenderRequest(missing)).toBe('invalid documentRevision')
  })
})

describe('validateRenderRequest — inputTruncated (host truncation signal)', () => {
  it('accepts both boolean values', () => {
    expect(validateRenderRequest(validReq({ inputTruncated: false }))).toBeNull()
    expect(validateRenderRequest(validReq({ inputTruncated: true }))).toBeNull()
  })

  it('rejects a missing or non-boolean inputTruncated', () => {
    const missing = validReq()
    delete (missing as { inputTruncated?: unknown }).inputTruncated
    expect(validateRenderRequest(missing)).toBe('invalid inputTruncated')
    expect(validateRenderRequest(validReq({ inputTruncated: 'no' as never }))).toBe(
      'invalid inputTruncated',
    )
    expect(validateRenderRequest(validReq({ inputTruncated: 1 as never }))).toBe(
      'invalid inputTruncated',
    )
  })
})

describe('validateRenderRequest — editing gate (v2)', () => {
  it('rejects an editing view when the host did not grant the editing capability', () => {
    const req = validReq({
      view: { interaction: 'editing', surface: 'rendered' },
      capabilities: { editing: false, export: false, webToolbar: true },
    })
    expect(validateRenderRequest(req)).toBe('editing view without editing capability')
  })

  it('rejects an editing view for a preRendered-only (Path B) payload', () => {
    const req = validReq({
      view: { interaction: 'editing', surface: 'rendered' },
      capabilities: { editing: true, export: true, webToolbar: false },
      preRendered: validResult(),
    })
    delete (req as { markdown?: string }).markdown
    expect(validateRenderRequest(req)).toBe('editing view does not support preRendered')
  })

  it('rejects editing + preRendered even when markdown is ALSO present', () => {
    const req = validReq({
      view: { interaction: 'editing', surface: 'rendered' },
      capabilities: { editing: true, export: true, webToolbar: false },
      preRendered: validResult(),
    })
    expect(validateRenderRequest(req)).toBe('editing view does not support preRendered')
  })

  it('accepts a reading view WITH preRendered (the other direction)', () => {
    const req = validReq({ preRendered: validResult() })
    expect(validateRenderRequest(req)).toBeNull()
  })

  it('accepts an editing view with capability and markdown present', () => {
    const req = validReq({
      view: { interaction: 'editing', surface: 'source' },
      capabilities: { editing: true, export: true, webToolbar: false },
    })
    expect(validateRenderRequest(req)).toBeNull()
  })
})

describe('validateRenderRequest — renderToken (F6)', () => {
  it('accepts a token in the locked charset/length', () => {
    expect(validateRenderRequest(validReq({ renderToken: 'a'.repeat(16) }))).toBeNull()
    expect(validateRenderRequest(validReq({ renderToken: 'a'.repeat(128) }))).toBeNull()
  })

  it('rejects a too-short token (< 16)', () => {
    expect(validateRenderRequest(validReq({ renderToken: 'short-token' }))).toBe(
      'invalid renderToken',
    )
  })

  it('rejects a too-long token (> 128)', () => {
    expect(validateRenderRequest(validReq({ renderToken: 'a'.repeat(129) }))).toBe(
      'invalid renderToken',
    )
  })

  it('rejects uppercase / out-of-charset / attribute-breaking tokens', () => {
    expect(validateRenderRequest(validReq({ renderToken: 'A'.repeat(16) }))).toBe(
      'invalid renderToken',
    )
    expect(validateRenderRequest(validReq({ renderToken: 'tok/with/slash01' }))).toBe(
      'invalid renderToken',
    )
    expect(validateRenderRequest(validReq({ renderToken: 'tok"><script>xx' }))).toBe(
      'invalid renderToken',
    )
  })

  it('rejects a non-string token', () => {
    expect(validateRenderRequest(validReq({ renderToken: 123 as never }))).toBe(
      'invalid renderToken',
    )
  })
})

describe('validateRenderRequest — theme (F7)', () => {
  it('accepts a safe id stem and string customCss', () => {
    expect(validateRenderRequest(validReq({ theme: { id: 'typeset-2', customCss: 'p{}' } }))).toBeNull()
  })

  it('rejects an unsafe / path-traversing / empty id', () => {
    expect(validateRenderRequest(validReq({ theme: { id: '../etc/passwd', customCss: '' } }))).toBe(
      'invalid theme',
    )
    expect(validateRenderRequest(validReq({ theme: { id: 'Github', customCss: '' } }))).toBe(
      'invalid theme',
    )
    expect(validateRenderRequest(validReq({ theme: { id: '', customCss: '' } }))).toBe(
      'invalid theme',
    )
    expect(validateRenderRequest(validReq({ theme: { id: 'a'.repeat(65), customCss: '' } }))).toBe(
      'invalid theme',
    )
  })

  it('rejects a non-string customCss', () => {
    expect(
      validateRenderRequest(validReq({ theme: { id: 'github', customCss: 1 as never } })),
    ).toBe('invalid theme')
  })
})

describe('validateRenderRequest — settings.mathDelimiters (F7)', () => {
  it('accepts an empty list and any subset of the supported set', () => {
    expect(validateRenderRequest(validReq({ settings: { frontmatter: 'table', mathDelimiters: [] } }))).toBeNull()
    expect(
      validateRenderRequest(validReq({ settings: { frontmatter: 'raw', mathDelimiters: ['$'] } })),
    ).toBeNull()
  })

  it('rejects an unsupported delimiter value', () => {
    expect(
      validateRenderRequest(
        validReq({ settings: { frontmatter: 'table', mathDelimiters: ['$', '%%'] } }),
      ),
    ).toBe('invalid settings')
  })

  it('rejects a non-string delimiter', () => {
    expect(
      validateRenderRequest(
        validReq({ settings: { frontmatter: 'table', mathDelimiters: [42 as never] } }),
      ),
    ).toBe('invalid settings')
  })

  it('rejects a non-array mathDelimiters', () => {
    expect(
      validateRenderRequest(
        validReq({ settings: { frontmatter: 'table', mathDelimiters: '$' as never } }),
      ),
    ).toBe('invalid settings')
  })
})

describe('validateRenderRequest — assetMap (F7)', () => {
  it('accepts an absent or flat string→string map', () => {
    expect(validateRenderRequest(validReq({ assetMap: {} }))).toBeNull()
    expect(
      validateRenderRequest(validReq({ assetMap: { 'img/a.png': 'data:image/png;base64,AAAA' } })),
    ).toBeNull()
    const noMap = validReq()
    delete (noMap as { assetMap?: unknown }).assetMap
    expect(validateRenderRequest(noMap)).toBeNull()
  })

  it('rejects a map with a non-string value', () => {
    expect(
      validateRenderRequest(validReq({ assetMap: { 'img/a.png': 5 as never } })),
    ).toBe('invalid assetMap')
  })

  it('rejects an array masquerading as a map', () => {
    expect(validateRenderRequest(validReq({ assetMap: [] as never }))).toBe('invalid assetMap')
  })
})

describe('validateRenderRequest — preRendered deep checks (F7)', () => {
  it('rejects a stats block missing a numeric field', () => {
    const bad = validResult({
      stats: { renderMs: 1, bytes: 2, truncated: false, mathCount: 0 } as never,
    })
    expect(validateRenderRequest(validReq({ preRendered: bad }))).toBe('invalid preRendered')
  })

  it('rejects a stats block with a wrongly-typed field', () => {
    const bad = validResult({
      stats: {
        renderMs: 1,
        bytes: 2,
        truncated: 'no' as never,
        mathCount: 0,
        mermaidCount: 0,
      },
    })
    expect(validateRenderRequest(validReq({ preRendered: bad }))).toBe('invalid preRendered')
  })

  it('rejects assetRefs containing a non-string entry', () => {
    const bad = validResult({ assetRefs: ['ok.png', 7 as never] })
    expect(validateRenderRequest(validReq({ preRendered: bad }))).toBe('invalid preRendered')
  })
})

describe('mermaidRunIsCurrent (F5)', () => {
  it('is current only when generation AND theme both match', () => {
    expect(mermaidRunIsCurrent({ generation: 3, theme: 'dark' }, { generation: 3, theme: 'dark' })).toBe(
      true,
    )
  })

  it('is stale when the generation advanced (new render / placeholders replaced)', () => {
    expect(
      mermaidRunIsCurrent({ generation: 3, theme: 'dark' }, { generation: 4, theme: 'dark' }),
    ).toBe(false)
  })

  it('is stale when the theme changed (appearance switched mid-run)', () => {
    expect(
      mermaidRunIsCurrent({ generation: 3, theme: 'default' }, { generation: 3, theme: 'dark' }),
    ).toBe(false)
  })

  it('is stale when both differ', () => {
    expect(
      mermaidRunIsCurrent({ generation: 1, theme: 'default' }, { generation: 2, theme: 'dark' }),
    ).toBe(false)
  })
})

describe('mermaidDomAction (H3) — stale run cannot strand the current generation', () => {
  it('aborts a stale run even when placeholders are present (never consumes them)', () => {
    // A superseded run must leave the live `.mermaid` placeholders untouched for the current
    // generation — it must NOT inject old-theme SVGs over them.
    expect(mermaidDomAction(false, true)).toBe('abort')
    expect(mermaidDomAction(false, false)).toBe('abort')
  })

  it('renders a current run into the existing fresh placeholders', () => {
    expect(mermaidDomAction(true, true)).toBe('render')
  })

  it('repopulates when the current run finds NO placeholders (a stale run consumed them)', () => {
    // This is the H3 invariant: a superseded generation must not leave the DOM in a state
    // where the current generation has no placeholders to render — instead of rendering into
    // nothing, the current run resets the placeholders from the rendered HTML first.
    expect(mermaidDomAction(true, false)).toBe('repopulate')
  })
})
