/**
 * Rich-text export profile (DOCX/ODT) — `renderRichTextHTML(markdown)` (v1.1 plan,
 * "Export" section). Pure: no DOM, no window, no network. The output is fed to
 * `NSAttributedString(html:)` whose importer is a risk boundary, so this profile is
 * deliberately conservative and SELF-CONTAINED:
 *
 *  - math delimiters render as the ORIGINAL TeX source in monospace `<code>`/`<pre>`
 *    (KaTeX is never invoked — no .katex markup, no MathML, no fonts);
 *  - ```mermaid fences become a labeled plain `<pre>` with the diagram source;
 *  - code fences are plain `<pre><code>` (escaped, no highlight spans);
 *  - tables are simplified (no alignment style attributes);
 *  - images keep their `src` only for non-SVG `data:image/…` URIs within the
 *    per-image / per-document byte budgets (shared with refs.ts — G4/O6); anything
 *    else (remote, sibling, mdpreview-asset:, SVG, oversized) is replaced by an
 *    `[image: name]` placeholder and reported in `warnings`;
 *  - NO scripts, NO external fetched refs (`src="http…"`), NO `url()` / `@import`
 *    (`html:false` escapes raw HTML, and this profile emits no styles at all);
 *  - frontmatter is stripped (the properties panel is a preview affordance, not
 *    document content).
 *
 * Hyperlink `href`s are preserved — a link is a reference, not a fetched resource.
 */
import type { MarkdownIt } from 'markdown-it'
import type { FlavorProfile, RenderSettings } from '../bridge/host-contract'
import { createMarkdownIt } from '../core/markdownit'
import { applyMath } from '../math/katex-prerender'
import { splitFrontmatter } from '../frontmatter/properties'
import { escapeHtml } from '../core/sanitize'
import { MAX_DATA_URI_BYTES, MAX_TOTAL_DATA_URI_BYTES } from '../assets/refs'

export interface RichTextOptions {
  flavorProfile?: FlavorProfile
  settings?: RenderSettings
}

export interface RichTextResult {
  html: string
  /** One entry per image that was degraded to a placeholder (name + reason). */
  warnings: string[]
}

/**
 * Per-image cap on an inlined `data:` URI (≈ bytes; base64 is ASCII) — IMPORTED
 * from refs.ts (the render path's budget), never mirrored, so the two caps can't
 * drift (G4). `NSAttributedString(html:)` import cannot be cancelled, so anything
 * over budget must be dropped BEFORE the importer sees it.
 */
export const MAX_RICHTEXT_IMAGE_BYTES = MAX_DATA_URI_BYTES
/** Per-document cap summed across every inlined `data:` URI (same source as refs.ts). */
export const MAX_RICHTEXT_TOTAL_IMAGE_BYTES = MAX_TOTAL_DATA_URI_BYTES

const DEFAULT_PROFILE: FlavorProfile = {
  gfm: true,
  obsidian: true,
  math: true,
  mermaid: true,
  preset: 'smart-superset',
}

const DEFAULT_SETTINGS: RenderSettings = {
  frontmatter: 'hidden',
  mathDelimiters: ['$', '$$', '\\(', '\\[', '```math'],
}

/** Only `data:image/<type>;base64,<payload>` survives as an image source (mirrors R11). */
const DATA_IMAGE_RE = /^data:image\/[a-z0-9.+-]+;base64,[a-z0-9+/=\s]*$/i

/** `data:image/svg+xml` in ANY encoding — scriptable content, rejected outright (O6). */
const SVG_DATA_RE = /^data:image\/svg\b/i

/** Inline-math closer for each opener markup emitted by the math tokenizer. */
const MATH_CLOSERS: Record<string, string> = {
  $: '$',
  $$: '$$',
  '\\(': '\\)',
  '\\[': '\\]',
}

/** Reassemble the original delimited TeX from a math token (markup + content). */
function texWithDelimiters(markup: string, content: string): string {
  const close = MATH_CLOSERS[markup]
  return close ? `${markup}${content}${close}` : content
}

/** Plain, span-free code renderer — the importer gets monospace text, nothing else. */
function plainCodeBlock(code: string): string {
  return `<pre><code>${escapeHtml(code)}</code></pre>\n`
}

/**
 * Replace every `<img>` that may not reach the `NSAttributedString(html:)` importer
 * with an `[image: name]` text placeholder (name = alt text, else the src's
 * basename), collecting one warning per replacement (G4/O6). An image survives only
 * when its src is a non-SVG `data:image/…;base64,…` URI within BOTH byte budgets:
 *
 *  - `data:image/svg+xml` (any encoding) is rejected outright — SVG is scriptable
 *    content and the importer's handling of it is not a risk we accept;
 *  - a URI over {@link MAX_RICHTEXT_IMAGE_BYTES} is dropped (per-image cap);
 *  - once inlined URIs sum past {@link MAX_RICHTEXT_TOTAL_IMAGE_BYTES}, every
 *    further data: image is dropped (per-document budget) — the import cannot be
 *    cancelled, so the caps are enforced BEFORE the HTML crosses that boundary.
 *
 * Runs as a post-pass over the rendered HTML so it also covers embeds/reference
 * images — every path that can produce an `<img>` tag. Attribute values are
 * renderer-emitted (double-quoted, entity-escaped), so the tag-scoped regexes
 * cannot over-match. Exported pure for the Node unit tests.
 */
export function sanitizeRichTextImages(html: string): RichTextResult {
  const warnings: string[] = []
  let inlinedBytes = 0
  const out = html.replace(/<img\b[^>]*>/gi, (tag) => {
    const src = /\ssrc\s*=\s*"([^"]*)"/i.exec(tag)?.[1] ?? ''
    const alt = /\salt\s*=\s*"([^"]*)"/i.exec(tag)?.[1] ?? ''
    const basename = src.split(/[/\\]/).pop() ?? ''
    const name = alt.trim() || basename || 'unresolved'

    const replace = (reason: string): string => {
      warnings.push(`${reason}: ${name}`)
      return `[image: ${name}]`
    }

    if (SVG_DATA_RE.test(src)) return replace('SVG image not supported')
    if (!DATA_IMAGE_RE.test(src)) return replace('image not inlined')
    if (src.length > MAX_RICHTEXT_IMAGE_BYTES) return replace('image exceeds size limit')
    if (inlinedBytes + src.length > MAX_RICHTEXT_TOTAL_IMAGE_BYTES) {
      return replace('image budget exceeded')
    }
    inlinedBytes += src.length
    return tag
  })
  return { html: out, warnings }
}

/** Override math + fence renderers with the export-profile (TeX-verbatim) forms. */
function applyRichTextRules(md: MarkdownIt): void {
  // Inline math → original TeX, delimiters included, in monospace <code>.
  md.renderer.rules.math_inline = (tokens, idx) => {
    const t = tokens[idx]
    return `<code class="tex">${escapeHtml(texWithDelimiters(t.markup, t.content))}</code>`
  }
  // Display math → original TeX in a plain <pre>.
  md.renderer.rules.math_block = (tokens, idx) => {
    const t = tokens[idx]
    return plainCodeBlock(texWithDelimiters(t.markup || '$$', t.content))
  }
  // Fences: math → TeX verbatim; mermaid → labeled source block; anything else →
  // plain escaped <pre><code> (no highlight spans). Installed LAST so it wins over
  // the pipeline's math-fence handler.
  md.renderer.rules.fence = (tokens, idx) => {
    const token = tokens[idx]
    const info = token.info ? md.utils.unescapeAll(token.info).trim() : ''
    const lang = info.split(/\s+/g)[0]?.toLowerCase() ?? ''
    if (lang === 'math') return plainCodeBlock(token.content)
    if (lang === 'mermaid') {
      return `<p><strong>Mermaid diagram (source)</strong></p>\n${plainCodeBlock(token.content)}`
    }
    return plainCodeBlock(token.content)
  }
  // Simplified tables: drop alignment style attributes — bare cells import cleanly.
  md.renderer.rules.th_open = () => '<th>'
  md.renderer.rules.td_open = () => '<td>'
}

/**
 * Render markdown to the conservative rich-text HTML profile described above.
 * Deterministic and dependency-light: reuses the pipeline's markdown-it setup
 * (html:false, linkify, flavor plugins) with the export-profile render rules.
 * Returns the profile HTML plus one warning per degraded image, so the export UI
 * can surface fidelity loss loudly (locked decision: best-effort with loud limits).
 */
export function renderRichTextHTML(markdown: string, opts: RichTextOptions = {}): RichTextResult {
  const profile = opts.flavorProfile ?? DEFAULT_PROFILE
  const settings = opts.settings ?? DEFAULT_SETTINGS

  const { body } = splitFrontmatter(markdown)

  // mermaid:false — the `.mermaid` placeholder transform must NOT run; our own fence
  // rule labels the diagram source instead. The plain highlighter below means even
  // the default fence path would emit span-free code, but we override fences anyway.
  const md = createMarkdownIt({ ...profile, mermaid: false }, (code) => plainCodeBlock(code))
  if (profile.math) {
    applyMath(md, settings)
  }
  applyRichTextRules(md)

  return sanitizeRichTextImages(md.render(body))
}
