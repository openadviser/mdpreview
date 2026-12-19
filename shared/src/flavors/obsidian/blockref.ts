import type MarkdownIt from 'markdown-it'
import type StateInline from 'markdown-it/lib/rules_inline/state_inline.mjs'

/** Trailing block-id marker: `^abc123` (must start alphanumeric). */
const BLOCK_ID_RE = /^\^([A-Za-z0-9][\w-]*)/

function esc(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}

/**
 * Styled, non-navigating placeholder for content a standalone previewer cannot
 * resolve without a vault index — cross-note transclusion (`![[Note]]`) and block
 * references (`[[#^block]]`). Shared with wikilinks.ts.
 */
export function transclusionPlaceholder(label: string, kind: string): string {
  return (
    '<span class="md-embed md-embed-unsupported" data-embed-kind="' +
    esc(kind) +
    '" title="Not available in preview">' +
    esc(label) +
    '</span>'
  )
}

/**
 * Strips trailing `^blockid` markers (Obsidian hides these anchors in reading
 * view). A marker only matches when it is preceded by whitespace / line-start and
 * is the last non-whitespace token on its line.
 */
export default function obsidianBlockRef(md: MarkdownIt): void {
  void md // plugin receives md for symmetry; the rule below is self-contained

  function blockIdRule(state: StateInline, _silent: boolean): boolean {
    const pos = state.pos
    if (state.src.charCodeAt(pos) !== 0x5e /* ^ */) return false

    // Must be at line-start or preceded by whitespace.
    if (pos > 0) {
      const prev = state.src.charCodeAt(pos - 1)
      if (prev !== 0x20 /* space */ && prev !== 0x09 /* tab */ && prev !== 0x0a /* \n */) {
        return false
      }
    }

    const m = BLOCK_ID_RE.exec(state.src.slice(pos, state.posMax))
    if (!m) return false

    // Must be trailing: only whitespace until end-of-line / end-of-input.
    let after = pos + m[0].length
    while (after < state.posMax) {
      const c = state.src.charCodeAt(after)
      if (c === 0x20 || c === 0x09) {
        after++
        continue
      }
      break
    }
    if (after < state.posMax && state.src.charCodeAt(after) !== 0x0a) return false

    // Strip the marker (emit nothing).
    state.pos = pos + m[0].length
    return true
  }

  md.inline.ruler.before('emphasis', 'obsidian_blockid', blockIdRule)
}
