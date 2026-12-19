/**
 * Source-line mapping (v1.1 plan, M1a; extended by v1.2 P0.1) — a markdown-it
 * core rule that emits `data-source-start` / `data-source-end` on TOP-LEVEL
 * block tokens PLUS `list_item_open` tokens at ANY nesting level, so the app's
 * live-preview block editing (M2a) can address each block's source lines and
 * (P0.1) each list item individually — `closest()` in the viewer resolves the
 * innermost attributed ancestor, giving item-level edit granularity.
 *
 * LOCKED SEMANTICS (host-contract header): line numbers are 0-BASED,
 * END-EXCLUSIVE (`[start, end)`), and FULL-DOCUMENT — markdown-it maps are
 * body-relative (the pipeline renders the frontmatter-stripped body), so the
 * pipeline passes `splitFrontmatter().bodyStartLine` via `env.sourceLineOffset`
 * and this rule adds it. Tokens with a null `map` are skipped gracefully.
 *
 * The renderer ALWAYS emits these attributes (one render path; inert in the
 * read-only appex). Export strips them (`stripSourceAttributes` /
 * `stripViewerChrome`); the generated Properties panel is prepended as a plain
 * HTML string and never passes through this rule, so it carries NO source attrs.
 *
 * Pure — no DOM, no window, no network.
 */
import type MarkdownIt from 'markdown-it'
import type Token from 'markdown-it/lib/token.mjs'

/** The env key the pipeline uses to pass the frontmatter line offset. */
export interface SourceMapEnv {
  sourceLineOffset?: number
}

/**
 * Top-level block tokens that carry source attrs AND render through markdown-it's
 * default `renderToken` (which serializes token attrs). `fence` is handled by a
 * renderer wrapper below — the pipeline's highlighter returns a verbatim `<pre>`
 * block and the Mermaid placeholder override builds its own string, both of which
 * bypass `renderAttrs`. Scope is locked by the plan: paragraph, heading,
 * blockquote, top-level list, fence, table, hr — plus (P0.1) `list_item_open`
 * at any level, handled separately in the core rule below.
 */
const SOURCE_MAPPED_OPEN_TYPES = new Set([
  'paragraph_open',
  'heading_open',
  'blockquote_open',
  'bullet_list_open',
  'ordered_list_open',
  'table_open',
  'hr',
])

/** Read a sane non-negative integer offset out of the (untyped) render env. */
function lineOffset(env: unknown): number {
  if (env !== null && typeof env === 'object') {
    const v = (env as SourceMapEnv).sourceLineOffset
    if (typeof v === 'number' && Number.isInteger(v) && v > 0) return v
  }
  return 0
}

/** Full-document `[start, end)` for a token, or null when it has no map. */
function sourceRange(token: Token, env: unknown): { start: number; end: number } | null {
  if (!token.map) return null
  const offset = lineOffset(env)
  return { start: token.map[0] + offset, end: token.map[1] + offset }
}

/**
 * Append the two source attrs into a renderer-emitted fragment's FIRST opening tag
 * (immediately before its `>`), preserving the tag's existing attribute prefix so
 * downstream detection like `<pre class="mermaid"` keeps matching by prefix.
 */
function injectLeadingAttrs(html: string, start: number, end: number): string {
  return html.replace(
    /^(<[a-zA-Z][^>]*)>/,
    `$1 data-source-start="${start}" data-source-end="${end}">`,
  )
}

/**
 * Trailing-blank clamp for list items (P0.1/F5). markdown-it's list rule sets a
 * `list_item_open` token's `map[1]` to the line where item scanning STOPPED,
 * which for loose lists (and the last item before trailing blanks/EOF) includes
 * the blank separator line(s) AFTER the item's content. Emitting that overshoot
 * would make every item-level commit silently eat one blank line per edit
 * (loose list collapses to tight, blocks merge). Clamp: walk `end` back over
 * whitespace-only lines, never past `start + 1`. Blankness is judged in the
 * RENDER SOURCE (`state.src` — already newline-normalized by markdown-it's core
 * `normalize` rule, so a plain '\n' split is exact); a `>`-only separator line
 * inside a blockquote is NOT whitespace-only and is deliberately kept — slicing
 * it round-trips the same content. `lines` is split lazily once per render.
 */
function clampItemEnd(map: [number, number], lines: readonly string[]): number {
  let end = map[1]
  while (end - 1 > map[0] && (lines[end - 1] ?? '').trim() === '') end -= 1
  return end
}

/**
 * Install the source-map core rule + fence renderer wrapper. Install LAST — after
 * every other fence override (Mermaid placeholder, math fence) — so the attr
 * injection wraps the outermost fence renderer.
 */
export function installSourceMap(md: MarkdownIt): void {
  md.core.ruler.push('source_map', (state) => {
    // Lazily split ONCE per render, and only when a list item actually needs it.
    let lines: string[] | null = null
    for (const token of state.tokens) {
      // P0.1: `list_item_open` is attributed at ANY level (nested lists,
      // blockquoted lists, ordered lists — block tokens are FLAT in
      // `state.tokens` with `level` marking depth, so one pass sees them all).
      // Maps stay 0-based / end-exclusive / full-document — same locked
      // semantics, same frontmatter offset — but the end is clamped to the last
      // content line (see clampItemEnd) so ranges round-trip exactly.
      if (token.type === 'list_item_open') {
        if (!token.map) continue
        lines ??= state.src.split('\n')
        const offset = lineOffset(state.env)
        token.attrSet('data-source-start', String(token.map[0] + offset))
        token.attrSet('data-source-end', String(clampItemEnd(token.map, lines) + offset))
        continue
      }
      // All OTHER mapped types stay TOP-LEVEL only (nested lists / blockquote
      // children live at level > 0). NOTE: `closest()` in the viewer can now
      // land on a nested block — an <li> at any depth (P0.1); the viewer's
      // EditDomTarget model handles the non-top-level case.
      if (token.level !== 0) continue
      if (!SOURCE_MAPPED_OPEN_TYPES.has(token.type)) continue
      const range = sourceRange(token, state.env)
      if (!range) continue
      token.attrSet('data-source-start', String(range.start))
      token.attrSet('data-source-end', String(range.end))
    }
  })

  const prevFence = md.renderer.rules.fence
  md.renderer.rules.fence = (tokens, idx, options, env, self) => {
    const out = prevFence
      ? prevFence(tokens, idx, options, env, self)
      : self.renderToken(tokens, idx, options)
    const token = tokens[idx]
    if (token.level !== 0) return out
    const range = sourceRange(token, env)
    if (!range) return out
    return injectLeadingAttrs(out, range.start, range.end)
  }
}
