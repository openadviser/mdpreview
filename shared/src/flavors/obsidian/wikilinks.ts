import type MarkdownIt from 'markdown-it'
import type StateInline from 'markdown-it/lib/rules_inline/state_inline.mjs'
import { transclusionPlaceholder } from './blockref'

/** Extensions treated as embeddable images for `![[file]]`. */
const IMAGE_EXT_RE = /\.(png|jpe?g|gif|svg|webp|bmp|ico|avif|heic|tiff?)$/i

/**
 * Adversarial scan bound (R18): the `]]` closer is searched within at most this
 * many chars of the opener. This both rejects absurdly long "wikilinks" and caps
 * the per-`[[` `indexOf` cost, so a document full of unmatched `[[` cannot drive
 * O(n²) rescans to end-of-input.
 */
const MAX_WIKILINK_LEN = 1024

/**
 * Obsidian wikilinks and embeds:
 * - `[[Note]]`, `[[Note#Heading]]`, `[[Note|Alias]]` → styled, non-navigating
 *   `<a class="wikilink" href="#">` (best-effort; the previewer can't follow vault links).
 * - `![[image.png]]` (and `|size` / `|alt`) → `<img class="wikilink-embed">`; the `src`
 *   is the raw relative ref, rewritten downstream by the asset pipeline.
 * - `![[Note]]` / `[[#^block]]` → styled "not available in preview" placeholder chip.
 */
export default function obsidianWikilinks(md: MarkdownIt): void {
  const esc = (s: string): string => md.utils.escapeHtml(s)

  function displayFromTarget(target: string): string {
    const parts = target
      .split('#')
      .map((s) => s.trim())
      .filter((s) => s.length > 0)
    return parts.join(' > ') || target
  }

  function buildLink(target: string, display: string): string {
    return (
      '<a class="wikilink" href="#" data-href="' +
      esc(target) +
      '" role="link" aria-disabled="true">' +
      esc(display) +
      '</a>'
    )
  }

  function buildEmbed(target: string, alias: string): string {
    const path = target.split(/[#?]/)[0]
    if (IMAGE_EXT_RE.test(path)) {
      let width = ''
      let height = ''
      let alt = target.split('/').pop() || target
      if (alias) {
        const dim = /^(\d+)(?:x(\d+))?$/.exec(alias)
        if (dim) {
          width = dim[1]
          height = dim[2] || ''
        } else {
          alt = alias
        }
      }
      let html = '<img class="wikilink-embed" src="' + esc(target) + '" alt="' + esc(alt) + '"'
      if (width) html += ' width="' + esc(width) + '"'
      if (height) html += ' height="' + esc(height) + '"'
      html += '>'
      return html
    }
    // Non-image embed (note / pdf / audio …) — needs a vault index.
    return transclusionPlaceholder(alias || target, 'embed')
  }

  function wikilinkRule(state: StateInline, silent: boolean): boolean {
    const pos = state.pos
    const src = state.src
    let isEmbed = false
    let contentStart: number

    if (
      src.charCodeAt(pos) === 0x21 /* ! */ &&
      src.charCodeAt(pos + 1) === 0x5b /* [ */ &&
      src.charCodeAt(pos + 2) === 0x5b /* [ */
    ) {
      isEmbed = true
      contentStart = pos + 3
    } else if (src.charCodeAt(pos) === 0x5b /* [ */ && src.charCodeAt(pos + 1) === 0x5b /* [ */) {
      contentStart = pos + 2
    } else {
      return false
    }

    // R18: bounded `]]` search — only within MAX_WIKILINK_LEN of the opener and
    // never past posMax, so an unmatched `[[` costs O(MAX_WIKILINK_LEN), not O(n).
    const scanEnd = Math.min(state.posMax, contentStart + MAX_WIKILINK_LEN)
    const rel = src.slice(contentStart, scanEnd).indexOf(']]')
    if (rel === -1) return false
    const closeIdx = contentStart + rel

    const inner = src.slice(contentStart, closeIdx)
    if (inner.length === 0 || inner.indexOf('\n') !== -1) return false

    const pipeIdx = inner.indexOf('|')
    const target = (pipeIdx === -1 ? inner : inner.slice(0, pipeIdx)).trim()
    const alias = pipeIdx === -1 ? '' : inner.slice(pipeIdx + 1).trim()
    if (target.length === 0) return false

    let html: string
    if (isEmbed) {
      html = buildEmbed(target, alias)
    } else if (/#\^/.test(target) || target.charAt(0) === '^') {
      // Block reference — not resolvable in a standalone preview.
      html = transclusionPlaceholder(alias || displayFromTarget(target.replace(/#?\^/, '')), 'block')
    } else {
      html = buildLink(target, alias || displayFromTarget(target))
    }

    if (!silent) {
      const token = state.push('obsidian_wikilink', '', 0)
      token.content = html
    }
    state.pos = closeIdx + 2
    return true
  }

  md.inline.ruler.before('link', 'obsidian_wikilink', wikilinkRule)
  md.renderer.rules.obsidian_wikilink = (tokens, idx) => tokens[idx].content
}
