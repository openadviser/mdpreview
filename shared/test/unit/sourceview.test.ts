import { describe, it, expect, vi } from 'vitest'
import { renderSource, DEFAULT_MAX_BYTES } from '../../src/source/sourceview'

describe('renderSource', () => {
  it('wraps highlighted markdown in a SINGLE <pre> and calls the inner highlighter with the markdown grammar', () => {
    const highlight = vi.fn((code: string) => `HL(${code})`)
    const html = renderSource('# Hello', highlight)

    expect(highlight).toHaveBeenCalledTimes(1)
    expect(highlight).toHaveBeenCalledWith('# Hello', 'markdown')
    expect(html).toContain('class="source-view"')
    expect(html).toContain('<pre class="source-code">')
    expect(html).toContain('language-markdown')
    expect(html).toContain('HL(# Hello)')
    expect(html).not.toContain('source-view-truncated')
    // R19: exactly one outer <pre> — the inner highlighter must not double-wrap.
    expect((html.match(/<pre/g) ?? []).length).toBe(1)
  })

  it('degrades oversized documents to escaped, TRUNCATED plaintext + a notice without calling the highlighter', () => {
    const highlight = vi.fn((code: string) => `HL(${code})`)
    const big = '<b>tag</b> & "quotes" plus more text that exceeds the cap'
    const html = renderSource(big, highlight, { maxBytes: 21 })

    expect(highlight).not.toHaveBeenCalled()
    expect(html).toContain('source-view-truncated')
    expect(html).toContain('class="source-notice"')
    // The embedded prefix is escaped, never emitted live.
    expect(html).toContain('&lt;b&gt;tag&lt;/b&gt;')
    expect(html).toContain('&amp;')
    expect(html).toContain('&quot;quotes&quot;')
    expect(html).not.toContain('<b>tag</b>')
    // R19: the embedded bytes are TRULY capped — the tail past the budget is dropped.
    expect(html).not.toContain('exceeds the cap')
    expect(html).toContain('…')
  })

  it('truly caps embedded bytes for a multi-megabyte document (no verbatim inlining)', () => {
    const highlight = vi.fn((code: string) => `HL(${code})`)
    const huge = 'x'.repeat(2_000_000) // ~2 MB of ASCII
    const html = renderSource(huge, highlight)

    expect(highlight).not.toHaveBeenCalled()
    expect(html).toContain('source-view-truncated')
    // Output must be on the order of the cap, not the 2 MB input.
    expect(html.length).toBeLessThan(DEFAULT_MAX_BYTES + 2_000)
    expect(html.length).toBeLessThan(huge.length / 2)
  })

  it('uses the highlighter when exactly at the byte threshold', () => {
    const highlight = vi.fn((code: string) => `HL(${code})`)
    const input = 'abcde' // 5 bytes
    renderSource(input, highlight, { maxBytes: 5 })
    expect(highlight).toHaveBeenCalledTimes(1)
  })

  it('counts UTF-8 bytes, not code units, for the oversize check', () => {
    const highlight = vi.fn((code: string) => `HL(${code})`)
    // 'é' is 2 UTF-8 bytes; one char but over a 1-byte cap.
    renderSource('é', highlight, { maxBytes: 1 })
    expect(highlight).not.toHaveBeenCalled()
  })

  it('exposes a sane default threshold', () => {
    expect(DEFAULT_MAX_BYTES).toBeGreaterThan(100_000)
  })
})
