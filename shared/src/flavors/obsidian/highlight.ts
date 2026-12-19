import type MarkdownIt from 'markdown-it'
import type StateInline from 'markdown-it/lib/rules_inline/state_inline.mjs'
import type { Delimiter } from 'markdown-it/lib/rules_inline/state_inline.mjs'

const MARKER = 0x3d // '='

/**
 * Obsidian `==highlight==` → `<mark>…</mark>`.
 *
 * A faithful TypeScript port of `markdown-it-mark` (MIT): a `==` delimiter rule
 * that plugs into markdown-it's standard `balance_pairs` machinery so highlights
 * nest correctly with other inline markup. Emits `mark_open`/`mark_close` tokens
 * (tag `mark`), rendered by markdown-it's default token renderer — no raw HTML.
 */
export default function obsidianHighlight(md: MarkdownIt): void {
  function tokenize(state: StateInline, silent: boolean): boolean {
    const start = state.pos
    const marker = state.src.charCodeAt(start)

    if (silent) return false
    if (marker !== MARKER) return false

    const scanned = state.scanDelims(state.pos, true)
    let len = scanned.length
    const ch = String.fromCharCode(marker)

    if (len < 2) return false

    // Odd marker count: split off a single literal `=` text token.
    if (len % 2) {
      const token = state.push('text', '', 0)
      token.content = ch
      len--
    }

    for (let i = 0; i < len; i += 2) {
      const token = state.push('text', '', 0)
      token.content = ch + ch

      if (!scanned.can_open && !scanned.can_close) continue

      state.delimiters.push({
        marker,
        length: 0, // disable the "rule of 3" length checks meant for emphasis
        token: state.tokens.length - 1,
        end: -1,
        open: scanned.can_open,
        close: scanned.can_close,
      })
    }

    state.pos += scanned.length
    return true
  }

  function postProcess(state: StateInline, delimiters: Delimiter[]): void {
    const loneMarkers: number[] = []
    const max = delimiters.length

    for (let i = 0; i < max; i++) {
      const startDelim = delimiters[i]
      if (startDelim.marker !== MARKER) continue
      if (startDelim.end === -1) continue

      const endDelim = delimiters[startDelim.end]

      const tokenO = state.tokens[startDelim.token]
      tokenO.type = 'mark_open'
      tokenO.tag = 'mark'
      tokenO.nesting = 1
      tokenO.markup = '=='
      tokenO.content = ''

      const tokenC = state.tokens[endDelim.token]
      tokenC.type = 'mark_close'
      tokenC.tag = 'mark'
      tokenC.nesting = -1
      tokenC.markup = '=='
      tokenC.content = ''

      if (endDelim.token > 0) {
        const prev = state.tokens[endDelim.token - 1]
        if (prev.type === 'text' && prev.content === '=') {
          loneMarkers.push(endDelim.token - 1)
        }
      }
    }

    // Move stray single markers after subsequent mark_close tags.
    while (loneMarkers.length) {
      const i = loneMarkers.pop() as number
      let j = i + 1
      while (j < state.tokens.length && state.tokens[j].type === 'mark_close') j++
      j--
      if (i !== j) {
        const token = state.tokens[j]
        state.tokens[j] = state.tokens[i]
        state.tokens[i] = token
      }
    }
  }

  md.inline.ruler.before('emphasis', 'mark', tokenize)
  md.inline.ruler2.before('emphasis', 'mark', (state: StateInline): boolean => {
    const tokensMeta = state.tokens_meta
    const max = tokensMeta.length
    postProcess(state, state.delimiters)
    for (let curr = 0; curr < max; curr++) {
      const meta = tokensMeta[curr]
      if (meta && meta.delimiters) postProcess(state, meta.delimiters)
    }
    return false
  })
}
