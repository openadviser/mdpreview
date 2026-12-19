import { describe, it, expect } from 'vitest'
import {
  rewriteFontFacesToDataUris,
  inlineStylesheets,
  stripViewerChrome,
} from '../../src/export/inline'
// The canonical P0.4 chrome stripper (superset of inline.ts's pre-P0.4 copy,
// which must delegate here — integration seam). Aliased: same public name.
import { stripViewerChrome as stripViewerChromeP04 } from '../../src/export/strip'
import katexCss from '../../themes/katex.min.css?raw'

const WOFF2_URI = 'data:font/woff2;base64,AAAA'
// Lists the vendored fonts (only the file NAMES are used) via the eager `?raw`
// glob — this suite's tsconfig has no node:fs types (see test/glob-raw.d.ts).
const vendoredFonts = import.meta.glob('../../themes/fonts/*.woff2', {
  query: '?raw',
  import: 'default',
  eager: true,
})

describe('rewriteFontFacesToDataUris — @font-face refs become data: URIs', () => {
  it('replaces url(fonts/X.woff2) in all quoting forms via the full-ref key', () => {
    const css =
      '@font-face{src:url(fonts/KaTeX_Main-Regular.woff2) format("woff2");}' +
      "@font-face{src:url('fonts/KaTeX_Math-Italic.woff2');}" +
      '@font-face{src:url("fonts/KaTeX_Size1-Regular.woff2");}'
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, {
      'fonts/KaTeX_Main-Regular.woff2': WOFF2_URI,
      'fonts/KaTeX_Math-Italic.woff2': WOFF2_URI,
      'fonts/KaTeX_Size1-Regular.woff2': WOFF2_URI,
    })
    expect(out).not.toContain('url(fonts/')
    expect(out).not.toContain("url('fonts/")
    expect(out).not.toContain('url("fonts/')
    expect(out.match(/url\("data:font\/woff2;base64,AAAA"\)/g)).toHaveLength(3)
    expect(warnings).toEqual([])
  })

  it('also resolves basename-keyed maps', () => {
    const { css, warnings } = rewriteFontFacesToDataUris('src:url(fonts/X.woff2);', {
      'X.woff2': WOFF2_URI,
    })
    expect(css).toBe(`src:url("${WOFF2_URI}");`)
    expect(warnings).toEqual([])
  })

  it('removes the whole @font-face rule for a missing font and warns ONCE per distinct ref', () => {
    const css =
      '@font-face{font-family:M;src:url(fonts/Missing.woff2)}' +
      '@font-face{font-family:M2;src:url(fonts/Missing.woff2) format("woff2")}' +
      '@font-face{font-family:K;src:url(fonts/Kept.woff2)}'
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, {
      'fonts/Kept.woff2': WOFF2_URI,
    })
    // The un-inlinable rules are gone entirely — no url(fonts/…) may survive.
    expect(out).not.toContain('fonts/Missing.woff2')
    expect(out).not.toContain('font-family:M')
    expect(out).toContain(`font-family:K;src:url("${WOFF2_URI}")`)
    expect(warnings).toEqual(['font not inlined: fonts/Missing.woff2'])
  })

  it('neutralizes a missing fonts/ ref OUTSIDE @font-face to url("data:,") (never left dangling)', () => {
    const css = 'a{src:url(fonts/Missing.woff2)}b{src:url(fonts/Missing.woff2)}'
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, {})
    expect(out).toBe('a{src:url("data:,")}b{src:url("data:,")}')
    expect(out).not.toContain('fonts/')
    expect(warnings).toEqual(['font not inlined: fonts/Missing.woff2'])
  })

  it('treats a non-data: map value as missing (never interpolates a fetchable URL)', () => {
    const { css, warnings } = rewriteFontFacesToDataUris(
      '@font-face{src:url(fonts/X.woff2);}',
      { 'fonts/X.woff2': 'https://evil.example/X.woff2' },
    )
    expect(css).toBe('')
    expect(css).not.toContain('evil.example')
    expect(warnings).toEqual(['font not inlined: fonts/X.woff2'])
  })

  it('never reads inherited map properties', () => {
    const { css, warnings } = rewriteFontFacesToDataUris('@font-face{src:url(fonts/toString);}', {})
    expect(css).toBe('')
    expect(warnings).toHaveLength(1)
  })

  it('leaves non-fonts/ url() refs alone (image/theme refs are M2b Swift concerns)', () => {
    const css = 'body{background:url(img/x.png)}'
    expect(rewriteFontFacesToDataUris(css, {}).css).toBe(css)
  })
})

describe('rewriteFontFacesToDataUris — per-source src lists', () => {
  it('keeps the inlinable woff2 source and drops the woff/ttf alternates WITHOUT warning', () => {
    const css =
      '@font-face{font-family:KaTeX_Main;font-weight:400;' +
      'src:url(fonts/KaTeX_Main-Regular.woff2) format("woff2"),' +
      'url(fonts/KaTeX_Main-Regular.woff) format("woff"),' +
      'url(fonts/KaTeX_Main-Regular.ttf) format("truetype")}'
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, {
      'fonts/KaTeX_Main-Regular.woff2': WOFF2_URI,
    })
    expect(out).toBe(
      `@font-face{font-family:KaTeX_Main;font-weight:400;src:url("${WOFF2_URI}") format("woff2")}`,
    )
    expect(warnings).toEqual([])
  })

  it('keeps a later source when an earlier one cannot be inlined', () => {
    const css = "@font-face{font-family:F;src:url('fonts/F.woff2') format('woff2'), url(\"fonts/F.woff\") format('woff')}"
    const woff = 'data:font/woff;base64,BBBB'
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, { 'F.woff': woff })
    expect(out).toBe(`@font-face{font-family:F;src:url("${woff}") format('woff')}`)
    expect(warnings).toEqual([])
  })

  it('tolerates whitespace and newlines around descriptors, entries and url() targets', () => {
    const css =
      '@font-face {\n  font-family: F;\n  src:\n    url( "fonts/F.woff2" ) format( "woff2" ),\n' +
      '    url(fonts/F.woff) format("woff");\n  font-display: block;\n}'
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, { 'fonts/F.woff2': WOFF2_URI })
    expect(out).toBe(
      `@font-face {\n  font-family: F;\n  src:\n    url("${WOFF2_URI}") format( "woff2" );\n  font-display: block;\n}`,
    )
    expect(out).not.toContain('fonts/')
    expect(warnings).toEqual([])
  })

  it('drops the rule and warns once per missing ref when NO source can be inlined', () => {
    const css =
      '@font-face{font-family:Gone;src:url(fonts/Gone.woff2) format("woff2"),url(fonts/Gone.woff) format("woff")}' +
      '.k{color:red}'
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, {})
    expect(out).toBe('.k{color:red}')
    expect(warnings).toEqual(['font not inlined: fonts/Gone.woff2', 'font not inlined: fonts/Gone.woff'])
  })

  it('keeps non-fonts/ sources (local()) but still warns when nothing was inlined', () => {
    const css = '@font-face{font-family:L;src:url(fonts/L.woff2) format("woff2"),local("Helvetica")}'
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, {})
    expect(out).toBe('@font-face{font-family:L;src:local("Helvetica")}')
    expect(warnings).toEqual(['font not inlined: fonts/L.woff2'])
  })

  it('does not split an existing data: URI source on its ; or , characters', () => {
    const css = `@font-face{font-family:D;src:url(${WOFF2_URI}) format("woff2"),url(fonts/D.ttf) format("truetype")}`
    const { css: out, warnings } = rewriteFontFacesToDataUris(css, {})
    expect(out).toBe(`@font-face{font-family:D;src:url(${WOFF2_URI}) format("woff2")}`)
    // The face still has a usable source, but no fonts/ ref was inlined here.
    expect(warnings).toEqual(['font not inlined: fonts/D.ttf'])
  })

  it('rewrites every @font-face rule of the shipped KaTeX stylesheet from a woff2-only map', () => {
    const ruleCount = (css: string): number => (css.match(/@font-face\s*\{/gi) ?? []).length
    const woff2Refs = new Set(katexCss.match(/fonts\/[A-Za-z0-9_-]+\.woff2/g) ?? [])
    const fontMap = Object.fromEntries([...woff2Refs].map((ref) => [ref, WOFF2_URI]))
    const total = ruleCount(katexCss)
    expect(total).toBeGreaterThan(0)
    expect(woff2Refs.size).toBe(total)

    const { css: out, warnings } = rewriteFontFacesToDataUris(katexCss, fontMap)
    expect(warnings).toEqual([])
    expect(ruleCount(out)).toBe(total)
    expect(out).not.toMatch(/url\(\s*['"]?fonts\//)
    expect(out.match(/url\("data:font\/woff2;base64,AAAA"\) format\("woff2"\)/g)).toHaveLength(total)
    expect(out).not.toMatch(/format\("(woff|truetype)"\)/)
  })

  it('the shipped KaTeX font-face sources all have a vendored woff2 file', () => {
    const woff2Refs = new Set(katexCss.match(/fonts\/[A-Za-z0-9_-]+\.woff2/g) ?? [])
    const vendored = new Set(Object.keys(vendoredFonts).map((path) => `fonts/${path.split('/').pop()}`))
    expect(woff2Refs.size).toBeGreaterThan(0)
    for (const ref of woff2Refs) expect(vendored.has(ref), ref).toBe(true)
  })
})

describe('inlineStylesheets — one <style>, cascade order, export invariants', () => {
  it('orders base → katex → theme → custom, custom LAST so it wins', () => {
    const { html: out, warnings } = inlineStylesheets({
      baseCss: '.base{a:1}',
      katexCss: '.katex{b:2}',
      themeCss: '.theme{c:3}',
      customCss: '.custom{d:4}',
    })
    expect(out.startsWith('<style>\n')).toBe(true)
    expect(out.endsWith('\n</style>')).toBe(true)
    const base = out.indexOf('.base')
    const katex = out.indexOf('.katex')
    const theme = out.indexOf('.theme')
    const custom = out.indexOf('.custom')
    expect(base).toBeGreaterThanOrEqual(0)
    expect(katex).toBeGreaterThan(base)
    expect(theme).toBeGreaterThan(katex)
    expect(custom).toBeGreaterThan(theme)
    expect(warnings).toEqual([])
  })

  it('omits absent/empty optional parts', () => {
    const { html, warnings } = inlineStylesheets({
      baseCss: '.base{a:1}',
      themeCss: '.theme{c:3}',
      customCss: '',
    })
    expect(html).toBe('<style>\n.base{a:1}\n.theme{c:3}\n</style>')
    expect(warnings).toEqual([])
  })

  it('strips @import rules from every part (no fetch at open time)', () => {
    const { html: out } = inlineStylesheets({
      baseCss: '.a{x:1}',
      themeCss: '@import url("https://evil.example/x.css"); .b{y:2}',
      customCss: "@import 'other.css';.c{z:3}",
    })
    expect(out).not.toMatch(/@import/i)
    expect(out).toContain('.b{y:2}')
    expect(out).toContain('.c{z:3}')
  })

  it('neutralizes absolute and protocol-relative url() targets but keeps data: URIs', () => {
    const { html: out, warnings } = inlineStylesheets({
      baseCss: `x{src:url("${WOFF2_URI}")}`,
      themeCss: 'y{background:url(https://evil.example/p.png)}',
      customCss: "z{background:url('//evil.example/p.png')} w{background:url(file:///etc/passwd)}",
    })
    expect(out).toContain(`url("${WOFF2_URI}")`)
    expect(out).not.toContain('evil.example')
    expect(out).not.toContain('file:')
    expect(out).toContain('url("data:,")')
    expect(warnings).toHaveLength(3)
  })

  it('neutralizes RELATIVE url() refs too — a standalone export resolves nothing', () => {
    const { html: out, warnings } = inlineStylesheets({
      baseCss: 'y{background:url(img/x.png)}',
      themeCss: "z{background:url('../up/esc.png')} w{cursor:url(fonts/left.woff2)}",
    })
    expect(out).not.toContain('img/x.png')
    expect(out).not.toContain('esc.png')
    expect(out).not.toContain('fonts/left.woff2')
    expect(out.match(/url\("data:,"\)/g)).toHaveLength(3)
    expect(warnings).toEqual([
      'stylesheet url() not inlined: img/x.png',
      'stylesheet url() not inlined: ../up/esc.png',
      'stylesheet url() not inlined: fonts/left.woff2',
    ])
  })

  it('warns once per distinct neutralized target across parts', () => {
    const { warnings } = inlineStylesheets({
      baseCss: 'a{background:url(img/x.png)}b{background:url(img/x.png)}',
      themeCss: 'c{background:url(img/x.png)}',
    })
    expect(warnings).toEqual(['stylesheet url() not inlined: img/x.png'])
  })

  it('cannot be broken out of via a </style> payload (no raw < survives)', () => {
    const { html: out } = inlineStylesheets({
      baseCss: '.a{x:1}',
      themeCss: '.b{y:2}',
      customCss: '</style><script>alert(1)</script>',
    })
    expect(out).not.toContain('<script')
    // The wrapper's own tags are the ONLY raw < in the output.
    expect(out.match(/</g)).toHaveLength(2)
    expect(out.startsWith('<style>')).toBe(true)
    expect(out.endsWith('</style>')).toBe(true)
  })
})

describe('stripViewerChrome — captured DOM loses toolbar/edit artifacts', () => {
  it('removes the REAL preview.html toolbar — a <header id="mdpreview-toolbar"> (O4)', () => {
    // Mirrors shared/preview.html: <header id="mdpreview-toolbar" hidden></header>,
    // populated by ensureToolbar with the toggle + Open-in-app buttons.
    const html =
      '<div class="wrap"><header id="mdpreview-toolbar"><button type="button" class="mdpreview-toggle" data-surface="rendered" aria-pressed="true">Rendered</button><button type="button" class="mdpreview-toggle" data-surface="source" aria-pressed="false">Source</button><button type="button" id="mdpreview-open-in-app" class="mdpreview-open-in-app">Open in MD Preview</button></header><p>body</p></div>'
    expect(stripViewerChrome(html)).toBe('<div class="wrap"><p>body</p></div>')
  })

  it('removes an EMPTY hidden header toolbar (pre-build capture)', () => {
    const html = '<div><header id="mdpreview-toolbar" hidden></header><p>x</p></div>'
    expect(stripViewerChrome(html)).toBe('<div><p>x</p></div>')
  })

  it('removes the toolbar container with its buttons', () => {
    const html =
      '<div class="wrap"><div id="mdpreview-toolbar"><button type="button" class="mdpreview-toggle" data-surface="rendered">Rendered</button><button type="button" class="mdpreview-toggle" data-surface="source">Source</button></div><p>body</p></div>'
    expect(stripViewerChrome(html)).toBe('<div class="wrap"><p>body</p></div>')
  })

  it('removes stray toggle and Open-in-app buttons outside the container', () => {
    const html =
      '<div><button class="mdpreview-open-in-app" id="mdpreview-open-in-app">Open in MD Preview</button><p>x</p></div>'
    expect(stripViewerChrome(html)).toBe('<div><p>x</p></div>')
  })

  it('removes live block-edit textareas and contenteditable artifacts (M2a)', () => {
    const html =
      '<div><textarea class="mdpreview-block-editor" rows="3">draft</textarea><p contenteditable="true">y</p></div>'
    expect(stripViewerChrome(html)).toBe('<div><p>y</p></div>')
  })

  it('composes with stripSourceAttributes (data-source-* gone too)', () => {
    const html =
      '<div class="mdpreview-preview"><p data-source-start="0" data-source-end="1">hi</p><div id="mdpreview-toolbar"><button class="mdpreview-toggle">Rendered</button></div></div>'
    expect(stripViewerChrome(html)).toBe('<div class="mdpreview-preview"><p>hi</p></div>')
  })

  it('leaves escaped document text mentioning the chrome untouched', () => {
    // Renderer output escapes markdown text, so a prose mention carries entities.
    const html = '<p>&lt;div id="mdpreview-toolbar"&gt; is chrome</p>'
    expect(stripViewerChrome(html)).toBe(html)
  })
})

describe('strip.ts stripViewerChrome — canonical P0.4 stripper (editing-lifecycle litter)', () => {
  it('strips tabindex="-1" (transient post-commit focus targets) but no other tabindex value', () => {
    const html = '<p tabindex="-1">focused once</p><main id="x" tabindex="-1"></main>'
    expect(stripViewerChromeP04(html)).toBe('<p>focused once</p><main id="x"></main>')
    // tabindex="0" (or anything else) is not the viewer's stamp — untouched.
    const other = '<div tabindex="0">kept</div>'
    expect(stripViewerChromeP04(other)).toBe(other)
  })

  it('strips aria-busy and data-entry attributes', () => {
    const html = '<section aria-busy="true" data-entry="keyboard"><p data-entry="mouse">x</p></section>'
    expect(stripViewerChromeP04(html)).toBe('<section><p>x</p></section>')
  })

  it('REMOVES a live block-edit textarea entirely — draft text never survives an export', () => {
    const html = '<div><textarea class="mdpreview-block-editor" rows="3" data-entry="mouse"># draft</textarea><p>y</p></div>'
    expect(stripViewerChromeP04(html)).toBe('<div><p>y</p></div>')
  })

  it('REMOVES the committed ghost too — the class TOKEN matches with extra classes (A2)', () => {
    // The ghost carries mdpreview-ghost + aria-busy; a whole-value class match
    // (inline.ts's pre-P0.4 pattern) would miss it and leak draft markdown.
    const html =
      '<div><textarea class="mdpreview-block-editor mdpreview-ghost" readonly aria-busy="true" rows="2">pending *edit*</textarea><p>kept</p></div>'
    expect(stripViewerChromeP04(html)).toBe('<div><p>kept</p></div>')
  })

  it('keeps parity with the inline.ts stripper: toolbar, stray buttons, data-source-*, contenteditable', () => {
    const html =
      '<div class="mdpreview-preview"><header id="mdpreview-toolbar"><button class="mdpreview-toggle">Rendered</button></header><p data-source-start="0" data-source-end="1" contenteditable="true">hi</p><button class="mdpreview-open-in-app">Open</button></div>'
    expect(stripViewerChromeP04(html)).toBe('<div class="mdpreview-preview"><p>hi</p></div>')
  })

  it('never touches escaped document text mentioning the stripped constructs', () => {
    const html = '<p>&lt;textarea class="mdpreview-block-editor"&gt; and tabindex=&quot;-1&quot; are chrome</p>'
    expect(stripViewerChromeP04(html)).toBe(html)
  })
})
