import type MarkdownIt from 'markdown-it'
import type StateInline from 'markdown-it/lib/rules_inline/state_inline.mjs'
import type StateBlock from 'markdown-it/lib/rules_block/state_block.mjs'

/**
 * Obsidian comments `%%…%%` — removed (hidden) from output.
 *
 * - Inline: `text %%hidden%% more` → the span (and its markers) is dropped.
 * - Block: a line starting with `%%` opens a comment that is consumed up to and
 *   including the line carrying the closing `%%` (single-line `%%…%%` allowed).
 *   An unterminated opener is NOT treated as a comment, so a stray `%%` can never
 *   silently eat the rest of the document.
 */
export default function obsidianComments(md: MarkdownIt): void {
  function inlineComment(state: StateInline, _silent: boolean): boolean {
    const pos = state.pos
    if (state.src.charCodeAt(pos) !== 0x25 /* % */) return false
    if (state.src.charCodeAt(pos + 1) !== 0x25) return false

    const close = state.src.indexOf('%%', pos + 2)
    if (close === -1 || close + 2 > state.posMax) return false

    // Consume the whole `%%…%%` span; emit nothing.
    state.pos = close + 2
    return true
  }

  function blockComment(
    state: StateBlock,
    startLine: number,
    endLine: number,
    silent: boolean,
  ): boolean {
    const start = state.bMarks[startLine] + state.tShift[startLine]
    const max = state.eMarks[startLine]
    if (start + 2 > max) return false
    if (state.src.charCodeAt(start) !== 0x25 || state.src.charCodeAt(start + 1) !== 0x25) {
      return false
    }

    let nextLine = startLine
    let found = false

    if (state.src.slice(start + 2, max).indexOf('%%') >= 0) {
      // Opens and closes on the same line.
      found = true
      nextLine = startLine + 1
    } else {
      nextLine = startLine + 1
      while (nextLine < endLine) {
        const ls = state.bMarks[nextLine] + state.tShift[nextLine]
        const le = state.eMarks[nextLine]
        nextLine++
        if (state.src.slice(ls, le).indexOf('%%') >= 0) {
          found = true
          break
        }
      }
    }

    if (!found) return false
    if (silent) return true

    // Consume the comment lines; produce no tokens.
    state.line = nextLine
    return true
  }

  md.inline.ruler.before('emphasis', 'obsidian_comment', inlineComment)
  md.block.ruler.before('fence', 'obsidian_comment', blockComment, {
    alt: ['paragraph', 'blockquote', 'list'],
  })
}
