/**
 * The one pure render function (plan §4.1).
 *
 *   renderToHTML(req: RenderRequest, opts?: RenderOptions): RenderResult
 *
 * No DOM, no window, no network — so it produces a byte-identical
 * {@link RenderResult} in the WKWebView (Path A) and in JavaScriptCore (Path B).
 * Mermaid SVG injection is webview-only post-processing and is explicitly NOT
 * part of this output (we only mark `needsMermaid`).
 */
import type { RenderRequest, RenderResult, RenderStats } from '../bridge/host-contract'
import { createMarkdownIt } from './markdownit'
import { makeHighlighter, makeInnerHighlighter } from '../highlight/highlight'
import { applyMath } from '../math/katex-prerender'
import { splitFrontmatter, renderProperties } from '../frontmatter/properties'
import { installSourceMap, type SourceMapEnv } from './source-map'
import { renderSource } from '../source/sourceview'
import { rewriteAssetUrls } from '../assets/refs'
import { utf8ByteLength } from './bytes'

/** Count surviving Mermaid placeholders emitted by the fence transform.
 *  Prefix match: the source-map rule appends `data-source-*` attrs before the `>`. */
function countMermaid(html: string): number {
  return (html.match(/<pre class="mermaid"[^>]*>/g) ?? []).length
}

/** Count KaTeX roots (one `class="katex"` per inline or display formula). */
function countMath(html: string): number {
  return (html.match(/class="katex"/g) ?? []).length
}

/**
 * Renderer-side options (v1.2 P0.6) — a FUNCTION argument, deliberately NOT a
 * `RenderRequest` field: `gen-contract.mjs` enumerates RenderRequest/HostMessage
 * fields and SCHEMA_VERSION stays 2, so contract shapes are untouched.
 *
 * `source: false` skips the `renderSource` + highlight pass entirely and yields
 * `sourceHtml: ''` — still a string, so every RenderResult validator passes
 * unchanged. The viewer uses it on apply-cycle renders when the source pane is
 * HIDDEN (`view.surface !== 'source'`): commits stop paying a
 * full-document hljs pass for a pane nobody sees. The viewer must treat
 * `sourceHtml === ''` as "keep previous source pane DOM + mark stale", never
 * blank the pane. Export and Path B always render source (omit opts).
 */
export interface RenderOptions {
  /** Render the source view (`sourceHtml`). Default true. */
  source?: boolean
}

/**
 * Render a {@link RenderRequest} into the full {@link RenderResult}.
 *
 * Ordered, deterministic stages (plan §4.1):
 *  1. split frontmatter,
 *  2. build markdown-it for the profile (+ math rules when enabled),
 *  3. render the body,
 *  4. prepend the Properties panel,
 *  5. rewrite local asset refs to `mdpreview-asset://<token>/…` (collecting refs),
 *  6. render the source view in the same pass (skipped when `opts.source === false`),
 *  7. detect surviving Mermaid placeholders,
 *  8. assemble the result.
 */
export function renderToHTML(req: RenderRequest, opts?: RenderOptions): RenderResult {
  const startMs = Date.now()
  const markdown = req.markdown ?? ''
  const profile = req.flavorProfile

  // (1) Frontmatter. `raw` is the verbatim source block, forwarded to
  //     renderProperties so 'raw' mode is source-faithful (F1).
  const { body, properties, raw, bodyStartLine } = splitFrontmatter(markdown)

  // (2) markdown-it for this profile. Math is layered on after construction
  //     because it needs the per-render delimiter settings. The source-map rule
  //     installs LAST so its fence attr-injection wraps every fence override.
  const md = createMarkdownIt(profile, makeHighlighter())
  if (profile.math) {
    applyMath(md, req.settings)
  }
  installSourceMap(md)

  // (3) Render the preview body. `sourceLineOffset` shifts the body-relative
  //     token maps to FULL-DOCUMENT lines (locked line-range semantics).
  const env: SourceMapEnv = { sourceLineOffset: bodyStartLine }
  let html = md.render(body, env)

  // (4) Prepend the Properties panel (empty string for 'hidden' or no frontmatter).
  const propertiesHtml = renderProperties(properties, req.settings.frontmatter, raw)
  if (propertiesHtml) {
    html = propertiesHtml + html
  }

  // (5) Rewrite local asset URLs: inline a validated/capped data: URI from the
  //     host-supplied assetMap when present (fallback path), else the
  //     `mdpreview-asset://` scheme (primary path). Collect the normalized refs so
  //     the host can build a data-URI map on the fallback path.
  const rewritten = rewriteAssetUrls(html, req.renderToken, req.assetMap)
  html = rewritten.html

  // (6) Source view — from the ORIGINAL markdown (incl. frontmatter), not the
  //     frontmatter-stripped body (R12), so Source mode is source-faithful. Uses
  //     the inner highlighter so renderSource owns the single <pre> wrapper (R19).
  //     P0.6: skipped when the caller declares the source pane hidden — '' is
  //     the "stale, keep previous pane DOM" sentinel (still a string; validators
  //     and the RenderResult contract are unchanged).
  const sourceHtml =
    opts?.source === false ? '' : renderSource(markdown, makeInnerHighlighter())

  // (7) Mermaid detection.
  const mermaidCount = countMermaid(html)
  const needsMermaid = mermaidCount > 0

  // (8) Assemble.
  const stats: RenderStats = {
    renderMs: Date.now() - startMs,
    bytes: utf8ByteLength(markdown),
    // The native host truncates before hand-off; the renderer only relays the signal.
    truncated: req.inputTruncated,
    mathCount: profile.math ? countMath(html) : 0,
    mermaidCount,
  }

  return {
    html,
    sourceHtml,
    needsMermaid,
    mermaidTheme: req.mermaidTheme,
    properties: properties ?? {},
    stats,
    assetRefs: rewritten.refs,
  }
}
