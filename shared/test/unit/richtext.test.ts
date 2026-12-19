import { describe, it, expect } from 'vitest'
import {
  renderRichTextHTML,
  sanitizeRichTextImages,
  MAX_RICHTEXT_IMAGE_BYTES,
  MAX_RICHTEXT_TOTAL_IMAGE_BYTES,
} from '../../src/export/richtext'
import { MAX_DATA_URI_BYTES, MAX_TOTAL_DATA_URI_BYTES } from '../../src/assets/refs'

/** 1x1 transparent PNG — a legal data: image that must survive the profile. */
const PNG_DATA_URI =
  'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='

/** A data: PNG whose total URI length is exactly `length` (padding is legal base64). */
function pngDataUriOfLength(length: number): string {
  const prefix = 'data:image/png;base64,'
  return prefix + 'A'.repeat(length - prefix.length)
}

/** The golden fixture: math + mermaid + code + table + images, all in one document. */
const FIXTURE = `---
title: export fixture
---

# Export

Inline math $E = mc^2$ and paren math \\(a+b\\).

$$\\int_0^1 x^2\\,dx = \\tfrac{1}{3}$$

\`\`\`math
\\sum_{i=1}^n i
\`\`\`

\`\`\`mermaid
flowchart LR
  A --> B
\`\`\`

\`\`\`swift
func greet() { print("hi") }
\`\`\`

| Left | Right |
|:-----|------:|
| a    | b     |

![local diagram](./diagram.png)
![remote](https://example.com/pic.png)
![inline](${PNG_DATA_URI})

A [link](https://example.com) stays a link.
`

describe('renderRichTextHTML — DOCX/ODT profile invariants', () => {
  const { html, warnings } = renderRichTextHTML(FIXTURE)

  it('never emits scripts', () => {
    expect(html).not.toContain('<script')
  })

  it('never emits katex markup (math is TeX source, not typeset output)', () => {
    expect(html).not.toContain('katex')
    expect(html).not.toContain('<math')
  })

  it('preserves the TeX source verbatim, delimiters included, in monospace elements', () => {
    expect(html).toContain('<code class="tex">$E = mc^2$</code>')
    expect(html).toContain('<code class="tex">\\(a+b\\)</code>')
    expect(html).toContain('$$\\int_0^1 x^2\\,dx = \\tfrac{1}{3}$$')
    // Fenced ```math block: content verbatim inside a plain <pre>.
    expect(html).toContain('<pre><code>\\sum_{i=1}^n i\n</code></pre>')
  })

  it('renders mermaid fences as a labeled plain source block (no .mermaid node)', () => {
    expect(html).toContain('<p><strong>Mermaid diagram (source)</strong></p>')
    expect(html).toContain('flowchart LR')
    expect(html).not.toContain('class="mermaid"')
  })

  it('renders code fences as plain pre/code with no highlight spans', () => {
    expect(html).toContain('func greet() { print(&quot;hi&quot;) }')
    expect(html).not.toContain('hljs')
    expect(html).not.toContain('<span class=')
  })

  it('emits simplified tables (no alignment style attributes)', () => {
    expect(html).toContain('<table>')
    expect(html).toContain('<th>Left</th>')
    expect(html).toContain('<td>a</td>')
    expect(html).not.toContain('style=')
  })

  it('keeps data: images, replaces local and remote images with placeholders', () => {
    expect(html).toContain(`src="${PNG_DATA_URI}"`)
    expect(html).toContain('[image: local diagram]')
    expect(html).toContain('[image: remote]')
    expect(html).not.toContain('src="http')
    expect(html).not.toContain('src="./')
    expect(html).not.toContain('mdpreview-asset:')
  })

  it('reports one warning per replaced image (the export UI surfaces degradation)', () => {
    expect(warnings).toEqual([
      'image not inlined: local diagram',
      'image not inlined: remote',
    ])
  })

  it('has no fetched external references, url() or @import anywhere', () => {
    expect(html).not.toMatch(/src="https?:/)
    expect(html).not.toContain('url(')
    expect(html).not.toContain('@import')
    expect(html).not.toContain('<link')
    expect(html).not.toContain('<style')
  })

  it('strips frontmatter and keeps hyperlinks (references, not fetched resources)', () => {
    expect(html).not.toContain('export fixture')
    expect(html).toContain('<a href="https://example.com">link</a>')
  })
})

describe('renderRichTextHTML — hardening edges', () => {
  it('escapes raw HTML (html:false) so crafted docs cannot smuggle live markup', () => {
    const { html } = renderRichTextHTML('<script>alert(1)</script>\n\n<img src="https://x/y.png">\n')
    expect(html).not.toContain('<script')
    expect(html).toContain('&lt;script&gt;')
    // The raw <img> is escaped text, not a tag — nothing for the importer to fetch.
    expect(html).not.toMatch(/<img\b/)
  })

  it('uses the alt-less src basename for placeholder naming', () => {
    const { html } = renderRichTextHTML('![](assets/chart.svg)\n')
    expect(html).toContain('[image: chart.svg]')
  })

  it('renders an empty document to empty output without throwing', () => {
    const { html, warnings } = renderRichTextHTML('')
    expect(html).toBe('')
    expect(warnings).toEqual([])
  })
})

describe('renderRichTextHTML — data-URI caps + SVG rejection (G4/O6)', () => {
  it('shares the per-image budget with refs.ts and documents the total budget', () => {
    // Imported, not mirrored — the caps can never silently drift apart.
    expect(MAX_RICHTEXT_IMAGE_BYTES).toBe(MAX_DATA_URI_BYTES)
    expect(MAX_RICHTEXT_TOTAL_IMAGE_BYTES).toBe(MAX_TOTAL_DATA_URI_BYTES)
  })

  it('never lets an SVG data: URI survive the full render as an <img> (E2E)', () => {
    // markdown-it's own validateLink already refuses svg data: hrefs, so the image
    // syntax degrades to inert escaped TEXT — no <img>, nothing for the importer to
    // decode. The post-pass below is the defense-in-depth arm behind it.
    const b64 = 'data:image/svg+xml;base64,PHN2ZyB4bWxucz0iIi8+'
    const { html } = renderRichTextHTML(`![vector](${b64})\n`)
    expect(html).not.toMatch(/<img\b/)
    expect(html).not.toContain('src=')
  })

  it('the image post-pass rejects data:image/svg+xml in ANY encoding — placeholder + warning', () => {
    // Tested through the exported pure post-pass: markdown-it's own validateLink
    // already blanks svg data: hrefs, so this layer is the defense-in-depth arm.
    const b64 = '<img src="data:image/svg+xml;base64,PHN2ZyB4bWxucz0iIi8+" alt="vector">'
    const utf8 = '<img src="data:image/svg+xml;utf8,%3Csvg%3E%3C/svg%3E" alt="inline svg">'
    const { html, warnings } = sanitizeRichTextImages(`<p>${b64}${utf8}</p>`)
    expect(html).not.toContain('svg+xml')
    expect(html).not.toContain('<img')
    expect(html).toBe('<p>[image: vector][image: inline svg]</p>')
    expect(warnings).toEqual([
      'SVG image not supported: vector',
      'SVG image not supported: inline svg',
    ])
  })

  it('caps each data: image at MAX_RICHTEXT_IMAGE_BYTES — oversized → placeholder + warning', () => {
    const atCap = pngDataUriOfLength(MAX_RICHTEXT_IMAGE_BYTES)
    const overCap = pngDataUriOfLength(MAX_RICHTEXT_IMAGE_BYTES + 1)
    const { html, warnings } = renderRichTextHTML(
      `![fits](${atCap})\n\n![too big](${overCap})\n`,
    )
    expect(html).toContain(`src="${atCap}"`)
    expect(html).not.toContain(overCap)
    expect(html).toContain('[image: too big]')
    expect(warnings).toEqual(['image exceeds size limit: too big'])
  })

  it('caps TOTAL inlined bytes at MAX_RICHTEXT_TOTAL_IMAGE_BYTES — the overflow image is dropped', () => {
    // Four cap-sized images exactly exhaust the 8 MB document budget; the fifth
    // (however small) must be replaced, never inlined.
    const full = pngDataUriOfLength(MAX_RICHTEXT_IMAGE_BYTES)
    const images = Array.from({ length: 4 }, (_, i) => `![ok ${i}](${full})`).join('\n\n')
    const { html, warnings } = renderRichTextHTML(`${images}\n\n![fifth](${PNG_DATA_URI})\n`)
    expect(html.match(new RegExp(`src="${full.slice(0, 40)}`, 'g'))).toHaveLength(4)
    expect(html).toContain('[image: fifth]')
    expect(html).not.toContain(`src="${PNG_DATA_URI}"`)
    expect(warnings).toEqual(['image budget exceeded: fifth'])
  })
})
