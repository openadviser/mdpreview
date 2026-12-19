/**
 * print.css belt-and-suspenders (C3#2): a PDF print can fire while the SOURCE
 * surface is active, in which case the preview pane carries the `hidden`
 * attribute (display:none). The Swift layer forces the rendered surface before
 * printing (first layer); print.css must ALSO force the pane visible in print
 * media (second layer), so a race/regression in the host can never yield a
 * blank PDF. These tests pin the load-bearing rules as text — print media
 * cannot be exercised in Node.
 */
import { describe, it, expect } from 'vitest'
import printCss from '../../themes/print.css?raw'

describe('print.css — the preview pane is forced visible in print media (C3#2)', () => {
  it('forces #mdpreview-root .mdpreview-preview to display: block !important', () => {
    expect(printCss).toMatch(
      /#mdpreview-root\s+\.mdpreview-preview[^{]*\{[^}]*display:\s*block\s*!important/,
    )
  })

  it('explicitly overrides the [hidden] attribute on the preview pane', () => {
    // The `hidden` attribute is how applySurface hides the pane behind the source
    // surface — print must beat it explicitly, not rely on selector luck.
    expect(printCss).toMatch(
      /\.mdpreview-preview\[hidden\][^{]*\{[^}]*display:\s*block\s*!important/,
    )
  })

  it('still hides the source pane, toolbar, and block editor on paper', () => {
    // The new visibility rule must not loosen the chrome-hiding rules.
    expect(printCss).toMatch(/\.mdpreview-source[^{]*,?[\s\S]*?display:\s*none\s*!important/)
    expect(printCss).toContain('#mdpreview-toolbar')
    expect(printCss).toContain('.mdpreview-block-editor')
  })
})

describe('print.css — v1.2 editor chrome stays off paper (P0.4 / A1)', () => {
  it('hides .mdpreview-block-editor as the print-path second line of defense (P0.4)', () => {
    // First line: the export stripper removes editor textareas from serialized
    // exports and the host settles edits before printing. Second line: a PDF
    // printed mid-edit must never show the raw-markdown textarea.
    expect(printCss).toMatch(
      /\.mdpreview-block-editor[^{}]*\{[^}]*display:\s*none\s*!important/,
    )
  })

  it('hides the #mdpreview-status live region on paper', () => {
    expect(printCss).toMatch(/#mdpreview-status[^{}]*\{[^}]*display:\s*none\s*!important/)
  })

  it('forces the light scheme at :root specificity (ties base.css B2, wins on order)', () => {
    // base.css B2 declares `:root { color-scheme: light dark }` at (0,1,0). A
    // plain `html` selector (0,0,1) would LOSE that fight and a dark-OS print
    // would keep dark UA form controls/scrollbars — the print force must sit on
    // `:root` (specificity tie → print.css loads after base.css → print wins).
    expect(printCss).toMatch(/:root\s*,\s*html\.appearance-dark\s*\{[^}]*color-scheme:\s*light/)
  })
})
