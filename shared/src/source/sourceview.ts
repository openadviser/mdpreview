/**
 * Source-view body rendering (IMPLEMENTATION_PLAN §4.10 / R2-I).
 *
 * Normal-size documents: the raw markdown highlighted with the `markdown` grammar
 * inside a single scrollable `<pre class="source-code">` (produced in the same render
 * pass as the preview body for an instant in-content toggle). The highlighter MUST be
 * the inner-only variant (`makeInnerHighlighter()`), so we never double-wrap `<pre>`
 * (R19).
 *
 * Oversized documents (> maxBytes): degrade to an escaped plaintext `<pre>` plus a
 * visible notice instead of full highlight.js tokenization — AND truly cap the
 * embedded bytes (R19): we slice the markdown down to the byte budget before
 * escaping, so a multi-megabyte body can never be inlined verbatim into the result.
 *
 * Pure: no DOM, no window, no network.
 */
import { utf8ByteLength } from '../core/bytes'

/** Default oversize threshold (~256 KB of UTF-8). */
export const DEFAULT_MAX_BYTES = 256_000

export interface SourceViewOptions {
  maxBytes?: number
}

export function renderSource(
  markdown: string,
  highlight: (code: string, lang: string) => string,
  opts?: SourceViewOptions,
): string {
  const maxBytes = opts?.maxBytes ?? DEFAULT_MAX_BYTES

  if (utf8ByteLength(markdown) > maxBytes) {
    // R19: cap the EMBEDDED bytes — never inline the full oversized body.
    const truncated = truncateToBytes(markdown, maxBytes)
    const ellipsis = truncated.length < markdown.length ? '\n…' : ''
    return (
      `<div class="source-view source-view-truncated">` +
      `<div class="source-notice" role="note">` +
      `This document is too large to display with syntax highlighting; showing truncated plain text.` +
      `</div>` +
      `<pre class="source-code source-plain"><code>${escapeHtml(truncated)}${ellipsis}</code></pre>` +
      `</div>`
    )
  }

  // The highlighter returns the inner highlighted HTML (markdown-it highlight contract);
  // we own the single outer <pre>. The `hljs` class lets the theme stylesheets apply.
  const inner = highlight(markdown, 'markdown')
  return (
    `<div class="source-view">` +
    `<pre class="source-code"><code class="hljs language-markdown">${inner}</code></pre>` +
    `</div>`
  )
}

/**
 * Return the longest prefix of `str` whose UTF-8 encoding is ≤ `maxBytes`, never
 * splitting a surrogate pair (so we never emit a lone half of a code point).
 */
function truncateToBytes(str: string, maxBytes: number): string {
  let bytes = 0
  let i = 0
  while (i < str.length) {
    const code = str.charCodeAt(i)
    let size: number
    let units = 1
    if (code < 0x80) {
      size = 1
    } else if (code < 0x800) {
      size = 2
    } else if (code >= 0xd800 && code <= 0xdbff) {
      const next = i + 1 < str.length ? str.charCodeAt(i + 1) : 0
      if (next >= 0xdc00 && next <= 0xdfff) {
        size = 4
        units = 2 // a full surrogate pair stays together
      } else {
        size = 3 // lone high surrogate → U+FFFD width
      }
    } else {
      size = 3
    }
    if (bytes + size > maxBytes) break
    bytes += size
    i += units
  }
  return str.slice(0, i)
}

function escapeHtml(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;')
}
