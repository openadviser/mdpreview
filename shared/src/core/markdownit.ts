/**
 * markdown-it factory for the renderer core.
 *
 * Locks the parser policy (plan §4.1): `html:false` so raw HTML is ESCAPED and
 * never executed (no DOMPurify in v1 — there is nothing live to sanitize),
 * `linkify:true`, `typographer:false`. Then layers the flavor plugin set from
 * the active {@link FlavorProfile} (which also switches the GFM built-ins —
 * tables, strikethrough, linkify — off when GFM is off). Pure — no DOM, no window — so the same
 * instance renders byte-identically in WKWebView (Path A) and JSC (Path B).
 */
import MarkdownItParser, { type MarkdownIt } from 'markdown-it'
import type { FlavorProfile } from '../bridge/host-contract'
import { applyProfile } from '../flavors/profiles'
import { escapeHtml } from './sanitize'

/**
 * Adversarial caps for the pure Mermaid fence transform (F4). The viewer renders
 * one `.mermaid` node per surviving placeholder, so an unbounded count/size of
 * diagrams is an unbounded layout cost. Over-cap fences degrade to an ordinary
 * ESCAPED code block (never a `.mermaid` node), so they are inert text.
 */
export const MERMAID_CAPS = {
  /** Maximum `.mermaid` placeholders emitted per document. */
  maxDiagrams: 50,
  /** Maximum source characters for a single diagram before it degrades to text. */
  maxSourceChars: 20_000,
} as const

/**
 * Build a configured markdown-it instance.
 *
 * @param profile   Which flavor feature-groups are enabled for this render.
 * @param highlight markdown-it `highlight` callback — returns the inner
 *                  highlighted HTML for a code fence (markdown-it wraps it).
 */
export function createMarkdownIt(
  profile: FlavorProfile,
  highlight: (code: string, lang: string) => string,
): MarkdownIt {
  const md = new MarkdownItParser({
    html: false,
    linkify: true,
    typographer: false,
    highlight,
  })

  applyProfile(md, profile)

  // Mermaid fences become inert placeholders the webview injector renders later
  // (plan §4.4). Detection downstream keys off `<pre class="mermaid">`. Only when
  // the profile enables Mermaid; otherwise the fence stays an ordinary code block.
  if (profile.mermaid) {
    installMermaidFence(md)
  }

  return md
}

/**
 * Override the `fence` renderer so ```mermaid → `<pre class="mermaid">…</pre>`.
 *
 * Bounded per document (F4): at most {@link MERMAID_CAPS.maxDiagrams} placeholders,
 * and a diagram whose source exceeds {@link MERMAID_CAPS.maxSourceChars} is not a
 * Mermaid node. Over-cap fences fall through to the default (escaped) code-block
 * renderer, so they are inert text the viewer never hands to Mermaid. The counter
 * lives in this closure; the pipeline builds a fresh markdown-it per document and
 * renders it once, so the count is per-document.
 */
function installMermaidFence(md: MarkdownIt): void {
  const defaultFence = md.renderer.rules.fence
  let mermaidCount = 0
  md.renderer.rules.fence = (tokens, idx, options, env, self) => {
    const token = tokens[idx]
    const info = token.info ? md.utils.unescapeAll(token.info).trim() : ''
    const lang = info.split(/\s+/g)[0]?.toLowerCase() ?? ''
    if (
      lang === 'mermaid' &&
      token.content.length <= MERMAID_CAPS.maxSourceChars &&
      mermaidCount < MERMAID_CAPS.maxDiagrams
    ) {
      mermaidCount++
      return `<pre class="mermaid">${escapeHtml(token.content)}</pre>\n`
    }
    // Not Mermaid, or over a cap → ordinary escaped code block (inert text).
    return defaultFence
      ? defaultFence(tokens, idx, options, env, self)
      : self.renderToken(tokens, idx, options)
  }
}
