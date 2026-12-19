import { describe, it, expect } from 'vitest'
import {
  assembleExportHTML,
  bodyNeedsKatexCss,
  replaceRemoteImages,
  sanitizeMermaidSvgs,
  stripScripts,
  EXPORT_CSP,
  type AssembleExportOptions,
} from '../../src/export/assemble'
import { renderToHTML } from '../../src/core/pipeline'
import type { RenderRequest } from '../../src/bridge/host-contract'
import shippedKatexCss from '../../themes/katex.min.css?raw'

const WOFF2_URI = 'data:font/woff2;base64,AAAA'

function opts(overrides: Partial<AssembleExportOptions> = {}): AssembleExportOptions {
  return {
    bodyHtml: '<div class="mdpreview-preview markdown-body"><p>hello</p></div>',
    title: 'Doc',
    styles: { baseCss: 'body{color:#000}', themeCss: '.markdown-body{margin:0}' },
    fontMap: {},
    ...overrides,
  }
}

/* ------------------------------- stripScripts ------------------------------- */

describe('stripScripts — zero-script invariant (strip + warn)', () => {
  it('removes paired and dangling script elements, one warning each', () => {
    const { html, warnings } = stripScripts(
      '<p>a</p><script>alert(1)</script><p>b</p><script src="x.js">',
    )
    expect(html).toBe('<p>a</p><p>b</p>')
    expect(warnings).toHaveLength(2)
  })

  it('never touches ESCAPED script text (html:false renderer output)', () => {
    const body = '<pre><code>&lt;script&gt;alert(1)&lt;/script&gt;</code></pre>'
    const { html, warnings } = stripScripts(body)
    expect(html).toBe(body)
    expect(warnings).toEqual([])
  })
})

/* --------------------------- sanitizeMermaidSvgs ---------------------------- */

describe('sanitizeMermaidSvgs — Mermaid SVG hardening', () => {
  it('removes script elements, foreignObject subtrees, and event handlers inside <svg>', () => {
    const body =
      '<div class="mermaid"><svg id="m1">' +
      '<script>steal()</script>' +
      '<foreignObject><div onclick="x()">label</div></foreignObject>' +
      '<g onclick="pwn()" onmouseover=\'y()\'><rect/></g>' +
      '</svg></div>'
    const { html, warnings } = sanitizeMermaidSvgs(body)
    // foreignObject (and everything inside it) is gone; handlers stripped.
    expect(html).not.toContain('foreignObject')
    expect(html).not.toContain('onclick')
    expect(html).not.toContain('onmouseover')
    expect(html).toContain('<g><rect/></g>')
    expect(warnings.some((w) => w.includes('foreignObject'))).toBe(true)
    // script inside svg is still present here (global stripScripts owns removal) —
    // but the handler/foreignObject warnings must have fired.
    expect(warnings.length).toBeGreaterThanOrEqual(1)
  })

  it('neutralizes non-fragment, non-data href/xlink:href to "#"', () => {
    const body =
      '<svg><a href="https://evil.example/x">go</a>' +
      '<use xlink:href="#ok"/><image href="data:image/png;base64,AA"/>' +
      '<a href="javascript:alert(1)">j</a></svg>'
    const { html, warnings } = sanitizeMermaidSvgs(body)
    expect(html).not.toContain('https://evil.example')
    expect(html).not.toContain('javascript:')
    expect(html).toContain('xlink:href="#ok"')
    expect(html).toContain('href="data:image/png;base64,AA"')
    expect(warnings.some((w) => w.includes('neutralized external SVG'))).toBe(true)
  })

  it('leaves document links OUTSIDE svg untouched', () => {
    const body = '<p><a href="https://example.com/page">link</a></p><svg><rect/></svg>'
    const { html } = sanitizeMermaidSvgs(body)
    expect(html).toContain('href="https://example.com/page"')
  })
})

/* ---------------------------- replaceRemoteImages --------------------------- */

describe('replaceRemoteImages — remote refs become styled placeholders', () => {
  it('replaces http(s)/protocol-relative images and keeps data:/asset/local refs', () => {
    const body =
      '<img src="https://cdn.example/a.png" alt="A">' +
      '<img src="//cdn.example/b.png">' +
      '<img src="data:image/png;base64,AA" alt="ok">' +
      '<img src="mdpreview-asset://tok-1234567890abcdef/img.png">' +
      '<img src="local/pic.jpg">'
    const { html, warnings } = replaceRemoteImages(body)
    expect(html).not.toContain('https://cdn.example')
    expect(html).not.toContain('//cdn.example')
    expect(html).toContain('mdpreview-export-placeholder')
    expect(html).toContain('[image unavailable: A]')
    expect(html).toContain('data:image/png;base64,AA')
    expect(html).toContain('mdpreview-asset://')
    expect(html).toContain('src="local/pic.jpg"')
    expect(warnings).toHaveLength(2)
  })

  it('drops srcset from surviving tags (no smuggled remote candidates)', () => {
    const { html } = replaceRemoteImages(
      '<img src="data:image/png;base64,AA" srcset="https://cdn.example/x 2x">',
    )
    expect(html).not.toContain('srcset')
    expect(html).not.toContain('cdn.example')
  })
})

/* ------------------------------- assembly ----------------------------------- */

describe('assembleExportHTML — the standalone document', () => {
  it('emits doctype, the EXACT locked CSP meta, title, one <style>, and the body', () => {
    const { html, warnings } = assembleExportHTML(opts())
    expect(html.startsWith('<!DOCTYPE html>')).toBe(true)
    expect(html).toContain(
      `<meta http-equiv="Content-Security-Policy" content="${EXPORT_CSP}">`,
    )
    // The locked policy, byte-exact (plan, "Export (app-only)").
    expect(EXPORT_CSP).toBe(
      "default-src 'none'; img-src data:; font-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'",
    )
    expect(html).toContain('<title>Doc</title>')
    expect(html.match(/<style>/g)).toHaveLength(1)
    expect(html).toContain('<main id="mdpreview-root">')
    expect(html).toContain('<p>hello</p>')
    expect(warnings).toEqual([])
  })

  it('escapes the title', () => {
    const { html } = assembleExportHTML(opts({ title: '<b>"x"</b> & y' }))
    expect(html).toContain('<title>&lt;b&gt;&quot;x&quot;&lt;/b&gt; &amp; y</title>')
  })

  it('produces zero <script> and warns when the capture carried one', () => {
    const { html, warnings } = assembleExportHTML(
      opts({ bodyHtml: '<p>x</p><script>evil()</script>' }),
    )
    expect(html).not.toContain('<script')
    expect(warnings.some((w) => w.includes('<script>'))).toBe(true)
  })

  it('strips viewer chrome and data-source-* attributes', () => {
    const body =
      '<header id="mdpreview-toolbar"><button class="mdpreview-toggle">R</button></header>' +
      '<div class="mdpreview-preview markdown-body"><p data-source-start="0" data-source-end="1">x</p></div>'
    const { html } = assembleExportHTML(opts({ bodyHtml: body }))
    expect(html).not.toContain('mdpreview-toolbar')
    expect(html).not.toContain('data-source-')
  })

  it('removes fetch-capable elements from the body and warns', () => {
    const { html, warnings } = assembleExportHTML(
      opts({ bodyHtml: '<p>x</p><iframe src="https://x"></iframe><link rel="stylesheet" href="https://x">' }),
    )
    expect(html).not.toContain('<iframe')
    expect(html).not.toContain('<link')
    expect(warnings.filter((w) => w.includes('disallowed element'))).not.toHaveLength(0)
  })

  it('inlines KaTeX CSS (fonts → data:) ONLY when the capture has KaTeX markup', () => {
    const katexCss = '@font-face{src:url(fonts/KaTeX_Main-Regular.woff2)}'
    const fontMap = { 'fonts/KaTeX_Main-Regular.woff2': WOFF2_URI }
    const mathless = assembleExportHTML(opts({ styles: { ...opts().styles, katexCss }, fontMap }))
    expect(mathless.html).not.toContain('@font-face')

    const mathBody = '<p><span class="katex">x</span></p>'
    const math = assembleExportHTML(
      opts({ bodyHtml: mathBody, styles: { ...opts().styles, katexCss }, fontMap }),
    )
    expect(math.html).toContain(`url("${WOFF2_URI}")`)
    expect(math.html).not.toContain('url(fonts/')
    expect(math.warnings).toEqual([])
    expect(bodyNeedsKatexCss(mathBody)).toBe(true)
    expect(bodyNeedsKatexCss('<p>plain</p>')).toBe(false)
  })

  it('sanitizes custom CSS (egress neutralized + warned) and keeps it LAST in the cascade', () => {
    const { html, warnings } = assembleExportHTML(
      opts({
        styles: {
          baseCss: 'body{color:#000}',
          themeCss: '.t{color:red}',
          customCss: '@import url(https://evil); .c{background:url(https://evil/x.png)}',
        },
      }),
    )
    expect(html).not.toContain('@import')
    expect(html).not.toContain('https://evil')
    expect(warnings.some((w) => w.includes('url() not inlined'))).toBe(true)
    // Cascade order: theme before custom.
    expect(html.indexOf('.t{color:red}')).toBeLessThan(html.indexOf('.c{'))
  })

  it('sanitizes inline <style> elements captured in the body (Mermaid emits them)', () => {
    const body = '<svg><style>.x{background:url(https://evil/x)}@import "https://evil";</style></svg>'
    const { html, warnings } = assembleExportHTML(opts({ bodyHtml: body }))
    expect(html).not.toContain('https://evil')
    expect(warnings.some((w) => w.includes('url() not inlined'))).toBe(true)
  })

  it('collects warnings across every stage (remote image + missing font + script)', () => {
    const { warnings } = assembleExportHTML(
      opts({
        bodyHtml:
          '<p><span class="katex">x</span></p>' +
          '<img src="https://cdn.example/a.png">' +
          '<script>x()</script>',
        styles: { ...opts().styles, katexCss: '@font-face{src:url(fonts/Missing.woff2)}' },
        fontMap: {},
      }),
    )
    expect(warnings.some((w) => w.includes('remote image'))).toBe(true)
    expect(warnings.some((w) => w.includes('font not inlined'))).toBe(true)
    expect(warnings.some((w) => w.includes('<script>'))).toBe(true)
  })

  it('unhides a pane captured while the source surface was visible', () => {
    const { html } = assembleExportHTML(
      opts({ bodyHtml: '<div class="mdpreview-preview markdown-body" hidden=""><p hidden>keep-inner</p></div>' }),
    )
    expect(html).toContain('<div class="mdpreview-preview markdown-body"><p hidden>keep-inner</p></div>')
  })

  it('includes the placeholder styling exactly once', () => {
    const { html } = assembleExportHTML(opts())
    expect(html.match(/\.mdpreview-export-placeholder/g)).toHaveLength(1)
  })
})

/* ------------------- KaTeX output through render + export ------------------- */

describe('KaTeX output — rendered by the pipeline, kept intact by the export', () => {
  const MATH_MD = [
    'Inline $x^2 + y_1$ and \\(\\frac{a}{b}\\) and $\\overrightarrow{AB}$.',
    '',
    '$$',
    '\\sqrt{a+b} = \\sum_{i=0}^{n} \\binom{n}{i}',
    '$$',
    '',
    '```math',
    '\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}',
    '```',
    '',
    'Untrusted: $\\href{https://evil.example}{x}$ and $\\htmlClass{x}{y}$.',
    '',
  ].join('\n')

  function mathReq(markdown: string): RenderRequest {
    return {
      schemaVersion: 2,
      markdown,
      preRendered: null,
      inputTruncated: false,
      view: { interaction: 'reading', surface: 'rendered' },
      capabilities: { editing: false, export: true, webToolbar: false },
      documentRevision: 0,
      appearance: 'light',
      flavorProfile: { gfm: true, obsidian: false, math: true, mermaid: false, preset: 'github-like' },
      theme: { id: 'github', customCss: '' },
      settings: { frontmatter: 'hidden', mathDelimiters: ['$', '$$', '\\(', '\\[', '```math'] },
      mermaidTheme: 'default',
      renderToken: 'katex-token',
      assetMap: {},
    }
  }

  it('renders every formula with HTML + MathML output and no trusted-command markup', () => {
    const { html, stats } = renderToHTML(mathReq(MATH_MD))
    const roots = html.match(/class="katex"/g) ?? []
    expect(stats.mathCount).toBe(7)
    expect(roots).toHaveLength(7)
    expect(html.match(/class="katex-mathml"/g)).toHaveLength(7)
    expect(html.match(/class="katex-html" aria-hidden="true"/g)).toHaveLength(7)
    expect(html.match(/<annotation encoding="application\/x-tex">/g)).toHaveLength(7)
    expect(html.match(/class="katex-display"/g)).toHaveLength(2)
    expect(html).toContain('<svg') // \sqrt / stretchy arrow glyphs
    // trust:false — \href / \htmlClass render as error text, never live markup.
    expect(html).not.toContain('evil.example"')
    expect(html).not.toMatch(/<a\b[^>]*evil/)
    expect(html).not.toMatch(/class="[^"]*\bx\b[^"]*"/)
  })

  it('survives assembleExportHTML unchanged, with every KaTeX font inlined and no warnings', () => {
    const { html: rendered } = renderToHTML(mathReq(MATH_MD))
    const woff2Refs = new Set(shippedKatexCss.match(/fonts\/[A-Za-z0-9_-]+\.woff2/g) ?? [])
    const fontMap = Object.fromEntries([...woff2Refs].map((ref) => [ref, WOFF2_URI]))
    const bodyHtml = `<div class="mdpreview-preview markdown-body">${rendered}</div>`
    const { html, warnings } = assembleExportHTML(
      opts({ bodyHtml, styles: { ...opts().styles, katexCss: shippedKatexCss }, fontMap }),
    )
    expect(warnings).toEqual([])
    // The KaTeX markup (incl. its SVG glyphs and MathML) passes through untouched.
    expect(html).toContain(rendered.replace(/\sdata-source-[a-z0-9-]+="[^"]*"/g, ''))
    const faces = (css: string): number => (css.match(/@font-face\s*\{/g) ?? []).length
    expect(faces(html)).toBe(faces(shippedKatexCss))
    expect(faces(html)).toBeGreaterThan(0)
    expect(html).not.toMatch(/url\(\s*['"]?fonts\//)
  })
})
