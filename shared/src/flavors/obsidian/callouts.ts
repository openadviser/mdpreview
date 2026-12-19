import type MarkdownIt from 'markdown-it'
import type StateCore from 'markdown-it/lib/rules_core/state_core.mjs'
import type Token from 'markdown-it/lib/token.mjs'

/** `[!type]` optional fold marker (`+`/`-`) and an optional same-line title. */
const CALLOUT_RE = /^\s*\[!([^\]\n]+)\]([+-]?)[ \t]*(.*)$/

function prettifyType(type: string): string {
  if (!type) return 'Note'
  return type.charAt(0).toUpperCase() + type.slice(1)
}

/**
 * Obsidian callouts:
 *
 * ```
 * > [!warning] Heads up
 * > body **markdown**
 * ```
 *
 * → `<div class="callout callout-warning" data-callout="warning">` with a
 * `.callout-title` header and a `.callout-content` body. Foldable callouts
 * (`[!type]-` / `[!type]+`) are rendered default-open. Common types are supported
 * generically (note/tip/warning/danger/info/quote/example/success/question/…) —
 * the type is lowercased and slugified into the class.
 *
 * Implemented as a core rule that rewrites parsed `blockquote_*` tokens, so the
 * body is fully markdown (lists, code, nested callouts) and the title is parsed
 * inline. The wrapper tokens use tag `div`, so markdown-it's default token
 * renderer emits them — no custom render rule required.
 *
 * R16: the rule is registered AFTER the `block` core rule and BEFORE `inline`, so
 * the inline tokens we create / rewrite are left UNPARSED (we only set their
 * `content`); markdown-it's own `inline` + `linkify` core rules then process them
 * exactly like ordinary inline content. We must NOT call `md.inline.parse`
 * ourselves — doing so (the old `core.ruler.push` placement, which ran after
 * inline/linkify) produced inconsistent linkify and double work inside callouts.
 */
export default function obsidianCallouts(md: MarkdownIt): void {
  function calloutRule(state: StateCore): void {
    const tokens = state.tokens

    for (let i = 0; i < tokens.length; i++) {
      if (tokens[i].type !== 'blockquote_open') continue

      const pOpen = tokens[i + 1]
      const inlineTok = tokens[i + 2]
      if (!pOpen || pOpen.type !== 'paragraph_open') continue
      if (!inlineTok || inlineTok.type !== 'inline') continue

      const content = inlineTok.content
      const nlIdx = content.indexOf('\n')
      const firstLine = nlIdx === -1 ? content : content.slice(0, nlIdx)
      const m = CALLOUT_RE.exec(firstLine)
      if (!m) continue

      const rawType = m[1].trim().toLowerCase()
      const type = rawType.replace(/[^a-z0-9-]/g, '') || 'note'
      const titleText = m[3].trim()
      const bodyText = nlIdx === -1 ? '' : content.slice(nlIdx + 1)

      // Find the matching blockquote_close (handles nested blockquotes).
      let depth = 0
      let closeIdx = -1
      for (let j = i; j < tokens.length; j++) {
        if (tokens[j].type === 'blockquote_open') depth++
        else if (tokens[j].type === 'blockquote_close') {
          depth--
          if (depth === 0) {
            closeIdx = j
            break
          }
        }
      }
      if (closeIdx === -1) continue

      // Rewrite the blockquote wrappers into callout wrappers.
      const openTok = tokens[i]
      openTok.type = 'callout_open'
      openTok.tag = 'div'
      openTok.attrs = null
      openTok.attrSet('class', 'callout callout-' + type)
      openTok.attrSet('data-callout', type)

      const closeTok = tokens[closeIdx]
      closeTok.type = 'callout_close'
      closeTok.tag = 'div'

      // Body tokens live between open and close (exclusive). We run before the
      // `inline` core rule, so we only set `content` and leave `children` empty
      // ([], not null) for markdown-it to parse + linkify in its normal passes.
      const hasInlineBody = bodyText.trim().length > 0
      let bodyTokens: Token[]
      if (hasInlineBody) {
        // Keep the first paragraph but strip the `[!type]` marker line from it.
        inlineTok.content = bodyText
        inlineTok.children = []
        bodyTokens = tokens.slice(i + 1, closeIdx)
      } else {
        // Title-only first line: drop that paragraph (open/inline/close).
        bodyTokens = tokens.slice(i + 4, closeIdx)
      }

      // Title header.
      const titleOpen = new state.Token('callout_title_open', 'div', 1)
      titleOpen.attrSet('class', 'callout-title')
      titleOpen.block = true

      const titleInline = new state.Token('inline', '', 0)
      const titleSrc = titleText || prettifyType(type)
      titleInline.content = titleSrc
      titleInline.children = [] // parsed by the `inline` core rule that runs next

      const titleClose = new state.Token('callout_title_close', 'div', -1)
      titleClose.block = true

      // Content wrapper.
      const contentOpen = new state.Token('callout_content_open', 'div', 1)
      contentOpen.attrSet('class', 'callout-content')
      contentOpen.block = true
      const contentClose = new state.Token('callout_content_close', 'div', -1)
      contentClose.block = true

      const inner: Token[] = [
        titleOpen,
        titleInline,
        titleClose,
        contentOpen,
        ...bodyTokens,
        contentClose,
      ]

      // Replace everything between open and close with the new inner tokens.
      tokens.splice(i + 1, closeIdx - (i + 1), ...inner)

      // Leave `i` on the callout_open; nested callouts are handled on later passes.
    }
  }

  // R16: after `block` (tokens exist) but before `inline` (children unparsed),
  // so the generated inline content gets markdown-it's normal inline + linkify.
  md.core.ruler.after('block', 'obsidian_callout', calloutRule)
}
