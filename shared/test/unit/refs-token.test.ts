import { describe, it, expect } from 'vitest'
import { isValidRenderToken, rewriteAssetUrls } from '../../src/assets/refs'

/** A 17-char token in the locked `/^[a-z0-9-]{16,128}$/` charset. */
const VALID_TOKEN = 'render-token-0001'

describe('isValidRenderToken (F6)', () => {
  it('accepts the locked lowercase/digit/hyphen charset at 16–128 chars', () => {
    expect(isValidRenderToken('a'.repeat(16))).toBe(true)
    expect(isValidRenderToken('a'.repeat(128))).toBe(true)
    expect(isValidRenderToken('render-token-0001')).toBe(true)
    expect(isValidRenderToken('0123456789abcdef')).toBe(true)
  })

  it('rejects out-of-range lengths', () => {
    expect(isValidRenderToken('a'.repeat(15))).toBe(false)
    expect(isValidRenderToken('a'.repeat(129))).toBe(false)
    expect(isValidRenderToken('')).toBe(false)
  })

  it('rejects uppercase and attribute/URL-breaking characters', () => {
    expect(isValidRenderToken('A'.repeat(16))).toBe(false)
    expect(isValidRenderToken('token/with/slash')).toBe(false)
    expect(isValidRenderToken('tok"><script>xxx')).toBe(false)
    expect(isValidRenderToken('tok en token tok')).toBe(false)
  })
})

describe('rewriteAssetUrls — defensive token interpolation (F6)', () => {
  it('interpolates a conforming token verbatim', () => {
    const { html } = rewriteAssetUrls('<img src="img/a.png">', 'render-token-0001')
    expect(html).toBe('<img src="mdpreview-asset://render-token-0001/img%2Fa.png">')
  })

  it('percent-encodes a non-conforming token so it cannot break out of src="…"', () => {
    const { html } = rewriteAssetUrls('<img src="img/a.png">', 'abc"/onerror=alert(1)')
    // The raw double-quote/slash must NOT appear inside the authority component.
    expect(html).not.toContain('mdpreview-asset://abc"')
    expect(html).toContain('mdpreview-asset://abc%22%2Fonerror')
    // Exactly the two attribute-delimiting quotes survive — no smuggled extra quote.
    expect((html.match(/"/g) ?? []).length).toBe(2)
  })

  it('is a no-op encode for a charset-valid but short legacy token', () => {
    // encodeURIComponent leaves [a-z0-9-] unreserved, so the existing short tokens are unchanged.
    const { html } = rewriteAssetUrls('<img src="img/a.png">', 'T')
    expect(html).toBe('<img src="mdpreview-asset://T/img%2Fa.png">')
  })
})

describe('rewriteAssetUrls — inherited assetMap property guard (H2)', () => {
  it('does not read an inherited prop (toString) — no throw, falls through to the scheme', () => {
    // `toString` is inherited from Object.prototype. A naive `assetMap[normalized]` reads the
    // function (non-string), which throws inside classifyDataUri (`uri.trim`); the hasOwnProperty
    // + string guard must skip it and rewrite to the mdpreview-asset:// scheme instead.
    const assetMap: Record<string, string> = {} // owns NOTHING — `toString` is inherited only.
    let result!: { html: string; refs: string[] }
    expect(() => {
      result = rewriteAssetUrls('<img src="toString">', VALID_TOKEN, assetMap)
    }).not.toThrow()
    expect(result.html).toBe(`<img src="mdpreview-asset://${VALID_TOKEN}/toString">`)
    expect(result.refs).toContain('toString')
  })

  it('still honors a genuinely OWN entry named like a prototype member', () => {
    const png = 'data:image/png;base64,AAAA'
    const assetMap: Record<string, string> = { toString: png }
    const { html } = rewriteAssetUrls('<img src="toString">', VALID_TOKEN, assetMap)
    expect(html).toBe(`<img src="${png}">`)
  })
})
