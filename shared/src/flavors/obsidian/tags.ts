import type MarkdownIt from 'markdown-it'
import type StateInline from 'markdown-it/lib/rules_inline/state_inline.mjs'

/** Tag body: letters / numbers / underscore / hyphen / slash (nested tags). */
const TAG_RE = /^#([\p{L}\p{N}_/-]+)/u

/**
 * A `#` only opens a tag when it sits at a tag boundary: start-of-string, after
 * whitespace, or after an "opening" punctuation char (brackets / quotes / inline
 * emphasis markers). This positively REJECTS URL-fragment and path contexts
 * (`https://x/#frag`, `path/to/#frag`) — where `#` follows `/` — and any context
 * where `#` follows a word char (`foo#bar`). Allow-list, not block-list, on
 * purpose: anything unexpected before `#` reads as text, not a tag.
 */
const ALLOWED_BEFORE_RE = /[\s([{<"'`*_~]/

/**
 * A canonical CSS hex color (`#fff`, `#ffff`, `#ffffff`, `#ffffffff`). These are
 * NOT tags even though they pass the letter test (`fff` contains letters).
 */
const HEX_COLOR_RE = /^(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/

/**
 * Obsidian inline tags: `#tag`, nested `#area/sub`. A tag must contain at least
 * one letter (purely numeric `#42` is treated as text, not a tag), respect tag
 * boundaries (so URL fragments / paths are not captured), and not be a CSS hex
 * color (`#fff`). Inline code is already tokenized away before this rule runs, so
 * `` `#code` `` is left untouched; fenced/indented code is block-level.
 */
export default function obsidianTags(md: MarkdownIt): void {
  function tagRule(state: StateInline, silent: boolean): boolean {
    const pos = state.pos
    if (state.src.charCodeAt(pos) !== 0x23 /* # */) return false
    // Boundary: start-of-string OR an allowed preceding char only.
    if (pos > 0 && !ALLOWED_BEFORE_RE.test(state.src.charAt(pos - 1))) return false

    const m = TAG_RE.exec(state.src.slice(pos, state.posMax))
    if (!m) return false

    const body = m[1]
    // Reject purely numeric / letter-less tags (#42, #-, #/ …).
    if (!/\p{L}/u.test(body)) return false
    // Reject CSS hex colors (#fff, #ffffff …).
    if (HEX_COLOR_RE.test(body)) return false

    if (!silent) {
      const token = state.push('obsidian_tag', '', 0)
      token.content =
        '<span class="tag" data-tag="' +
        md.utils.escapeHtml(body) +
        '">' +
        md.utils.escapeHtml('#' + body) +
        '</span>'
    }
    state.pos = pos + m[0].length
    return true
  }

  md.inline.ruler.before('link', 'obsidian_tag', tagRule)
  md.renderer.rules.obsidian_tag = (tokens, idx) => tokens[idx].content
}
