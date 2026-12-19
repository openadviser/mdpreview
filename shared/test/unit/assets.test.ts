import { describe, it, expect } from 'vitest'
import type { FlavorProfile } from '../../src/bridge/host-contract'
import {
  normalizeRef,
  extractAssetRefs,
  rewriteAssetUrls,
  MAX_DATA_URI_BYTES,
  MAX_TOTAL_DATA_URI_BYTES,
} from '../../src/assets/refs'

function profile(over: Partial<FlavorProfile> = {}): FlavorProfile {
  return {
    gfm: true,
    obsidian: true,
    math: false,
    mermaid: false,
    preset: 'smart-superset',
    ...over,
  }
}

describe('normalizeRef', () => {
  it('trims surrounding whitespace', () => {
    expect(normalizeRef('  img/a.png  ')).toBe('img/a.png')
  })

  it('percent-decodes references', () => {
    expect(normalizeRef('img/a%20b.png')).toBe('img/a b.png')
  })

  it('keeps malformed percent-escapes verbatim', () => {
    expect(normalizeRef('100%.png')).toBe('100%.png')
  })

  it('strips leading ./ segments and collapses redundant slashes', () => {
    expect(normalizeRef('./img/x.png')).toBe('img/x.png')
    expect(normalizeRef('img//x.png')).toBe('img/x.png')
    expect(normalizeRef('img/./x.png')).toBe('img/x.png')
  })

  it('leaves absolute paths and parent-escapes unchanged (host enforces the boundary)', () => {
    expect(normalizeRef('../secret.png')).toBe('../secret.png')
    expect(normalizeRef('/etc/passwd.png')).toBe('/etc/passwd.png')
  })

  it('collapses slash runs without a lookbehind, preserving a scheme:// prefix (R8)', () => {
    expect(normalizeRef('img///x.png')).toBe('img/x.png')
    expect(normalizeRef('https://example.com//a//b.png')).toBe('https://example.com/a/b.png')
    // No false collapse of the scheme separator itself.
    expect(normalizeRef('https://example.com/a.png')).toBe('https://example.com/a.png')
  })
})

describe('extractAssetRefs', () => {
  it('collects relative markdown image refs and skips http(s)/data', () => {
    const md = [
      '![a](img/a.png)',
      '![b](./img/b.png "title")',
      '![c](https://example.com/c.png)',
      '![d](data:image/png;base64,AAAA)',
    ].join('\n')
    expect(extractAssetRefs(md, profile())).toEqual(['img/a.png', 'img/b.png'])
  })

  it('collects Obsidian image embeds when obsidian is enabled, ignoring note transclusions', () => {
    const md = '![[pic.png]] and ![[img/photo.jpg|alt]] and ![[Note]] and ![[Note#Heading]]'
    expect(extractAssetRefs(md, profile())).toEqual(['pic.png', 'img/photo.jpg'])
  })

  it('ignores Obsidian embeds when obsidian is disabled', () => {
    const md = '![[pic.png]]'
    expect(extractAssetRefs(md, profile({ obsidian: false }))).toEqual([])
  })

  it('dedupes normalized references', () => {
    const md = '![x](img/a.png)\n![y](./img/a.png)'
    expect(extractAssetRefs(md, profile())).toEqual(['img/a.png'])
  })

  it('unwraps angle-bracketed urls with spaces', () => {
    const md = '![x](<img/a b.png>)'
    expect(extractAssetRefs(md, profile())).toEqual(['img/a b.png'])
  })

  it('resolves reference-style images (full / collapsed / shortcut) via link defs (R9)', () => {
    const full = '![the logo][logo]\n\n[logo]: img/logo.png'
    expect(extractAssetRefs(full, profile())).toEqual(['img/logo.png'])

    const collapsed = '![logo][]\n\n[logo]: img/logo.png'
    expect(extractAssetRefs(collapsed, profile())).toEqual(['img/logo.png'])

    const shortcut = '![logo]\n\n[logo]: img/logo.png'
    expect(extractAssetRefs(shortcut, profile())).toEqual(['img/logo.png'])
  })

  it('matches reference labels case-insensitively and unwraps <…> destinations', () => {
    const md = '![Pic][Logo]\n\n[logo]: <img/a b.png>'
    expect(extractAssetRefs(md, profile())).toEqual(['img/a b.png'])
  })

  it('skips reference-style images whose definition is remote or data', () => {
    const md = '![x][r]\n\n[r]: https://example.com/x.png'
    expect(extractAssetRefs(md, profile())).toEqual([])
  })

  it('does not treat an undefined reference label as an asset', () => {
    const md = '![x][missing]'
    expect(extractAssetRefs(md, profile())).toEqual([])
  })
})

describe('rewriteAssetUrls', () => {
  it('rewrites local <img src> to the mdpreview-asset scheme and returns normalized refs', () => {
    const { html, refs } = rewriteAssetUrls('<img alt="x" src="img/a.png">', 'TOKEN')
    expect(html).toBe('<img alt="x" src="mdpreview-asset://TOKEN/img%2Fa.png">')
    expect(refs).toEqual(['img/a.png'])
  })

  it('leaves http(s) and data URLs untouched', () => {
    const httpHtml = '<img src="https://example.com/c.png">'
    expect(rewriteAssetUrls(httpHtml, 'T').html).toBe(httpHtml)

    const dataHtml = '<img src="data:image/png;base64,AAAA">'
    expect(rewriteAssetUrls(dataHtml, 'T').html).toBe(dataHtml)
  })

  it('rewrites absolute filesystem paths unchanged-but-normalized (host enforces boundary)', () => {
    const { html, refs } = rewriteAssetUrls('<img src="/abs/x.png">', 'T')
    expect(html).toBe('<img src="mdpreview-asset://T/%2Fabs%2Fx.png">')
    expect(refs).toEqual(['/abs/x.png'])
  })

  it('handles single-quoted src and self-closing tags', () => {
    const { html } = rewriteAssetUrls("<img src='img/a.png' />", 'T')
    expect(html).toBe('<img src="mdpreview-asset://T/img%2Fa.png" />')
  })

  it('rewrites multiple images and dedupes the returned refs', () => {
    const input = '<img src="img/a.png"><p>x</p><img class="w" src="img/a.png">'
    const { html, refs } = rewriteAssetUrls(input, 'T')
    expect(refs).toEqual(['img/a.png'])
    expect(html).toContain('mdpreview-asset://T/img%2Fa.png')
    expect(html.match(/mdpreview-asset/g)?.length).toBe(2)
  })

  it('does not match data-src or srcset attributes', () => {
    const input = '<img data-src="img/a.png" srcset="img/b.png 2x" src="img/c.png">'
    const { refs } = rewriteAssetUrls(input, 'T')
    expect(refs).toEqual(['img/c.png'])
  })
})

describe('rewriteAssetUrls — assetMap data-URI fallback (R9)', () => {
  it('inlines a validated assetMap data URI in place of the scheme', () => {
    const map = { 'img/a.png': 'data:image/png;base64,AAAA' }
    const { html, refs } = rewriteAssetUrls('<img src="img/a.png">', 'T', map)
    expect(html).toBe('<img src="data:image/png;base64,AAAA">')
    expect(refs).toEqual(['img/a.png'])
  })

  it('matches the assetMap by NORMALIZED ref (./ and // collapsed)', () => {
    const map = { 'img/a.png': 'data:image/png;base64,AAAA' }
    const { html } = rewriteAssetUrls('<img src="./img//a.png">', 'T', map)
    expect(html).toBe('<img src="data:image/png;base64,AAAA">')
  })

  it('falls back to the scheme when the map entry is not a valid data:image URI', () => {
    const map = { 'img/a.png': 'not-a-data-uri' }
    const { html } = rewriteAssetUrls('<img src="img/a.png">', 'T', map)
    expect(html).toBe('<img src="mdpreview-asset://T/img%2Fa.png">')
  })

  it('uses the scheme when no map is provided or the ref is absent from the map', () => {
    expect(rewriteAssetUrls('<img src="img/a.png">', 'T').html).toBe(
      '<img src="mdpreview-asset://T/img%2Fa.png">',
    )
    expect(rewriteAssetUrls('<img src="img/a.png">', 'T', {}).html).toBe(
      '<img src="mdpreview-asset://T/img%2Fa.png">',
    )
  })
})

describe('rewriteAssetUrls — HTML entity decode before normalize (R10)', () => {
  it('decodes &amp; in the src so the host resolves the real path', () => {
    const { html, refs } = rewriteAssetUrls('<img src="img/a&amp;b.png">', 'T')
    expect(refs).toEqual(['img/a&b.png'])
    expect(html).toBe('<img src="mdpreview-asset://T/img%2Fa%26b.png">')
  })

  it('decodes numeric and hex character references', () => {
    const hex = rewriteAssetUrls('<img src="img/a&#x2F;b.png">', 'T')
    expect(hex.refs).toEqual(['img/a/b.png'])
    expect(hex.html).toBe('<img src="mdpreview-asset://T/img%2Fa%2Fb.png">')

    const dec = rewriteAssetUrls('<img src="img&#47;c.png">', 'T')
    expect(dec.refs).toEqual(['img/c.png'])
  })

  it('decodes the entity before matching the assetMap key', () => {
    const map = { 'img/a&b.png': 'data:image/png;base64,AAAA' }
    const { html } = rewriteAssetUrls('<img src="img/a&amp;b.png">', 'T', map)
    expect(html).toBe('<img src="data:image/png;base64,AAAA">')
  })
})

describe('rewriteAssetUrls — data: image caps (R11)', () => {
  const PLACEHOLDER = 'mdpreview-asset-placeholder'

  it('passes a small, valid data:image/...;base64 URI through untouched', () => {
    const ok = '<img src="data:image/png;base64,AAAA">'
    expect(rewriteAssetUrls(ok, 'T').html).toBe(ok)
  })

  it('replaces a non-image data: URI with a styled placeholder', () => {
    const { html } = rewriteAssetUrls('<img src="data:text/html;base64,AAAA">', 'T')
    expect(html).toContain(PLACEHOLDER)
    expect(html).not.toContain('data:text/html')
  })

  it('replaces a non-base64 data:image URI with a placeholder', () => {
    const { html } = rewriteAssetUrls('<img src="data:image/svg+xml,<svg/>">', 'T')
    expect(html).toContain(PLACEHOLDER)
  })

  it('replaces an oversized inline data:image with a placeholder', () => {
    const big = 'data:image/png;base64,' + 'A'.repeat(MAX_DATA_URI_BYTES)
    const { html } = rewriteAssetUrls(`<img src="${big}">`, 'T')
    expect(html).toContain(PLACEHOLDER)
    expect(html).not.toContain('AAAA')
  })

  it('replaces an oversized assetMap data:image with a placeholder', () => {
    const big = 'data:image/png;base64,' + 'A'.repeat(MAX_DATA_URI_BYTES)
    const { html } = rewriteAssetUrls('<img src="img/a.png">', 'T', { 'img/a.png': big })
    expect(html).toContain(PLACEHOLDER)
  })

  it('enforces a per-document total budget across multiple data:images', () => {
    // Each URI is under the per-image cap, but five together exceed the total cap.
    const uri = 'data:image/png;base64,' + 'A'.repeat(1_700_000)
    expect(uri.length).toBeLessThanOrEqual(MAX_DATA_URI_BYTES)
    expect(uri.length * 4).toBeLessThanOrEqual(MAX_TOTAL_DATA_URI_BYTES)
    expect(uri.length * 5).toBeGreaterThan(MAX_TOTAL_DATA_URI_BYTES)
    const input = `<img src="${uri}">`.repeat(5)
    const { html } = rewriteAssetUrls(input, 'T')
    const placeholders = html.match(/mdpreview-asset-placeholder/g) ?? []
    // First four fit the 8MB budget; the fifth overflows → exactly one placeholder.
    expect(placeholders.length).toBe(1)
  })
})
