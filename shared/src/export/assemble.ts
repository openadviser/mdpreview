/**
 * Self-contained HTML export assembly — the PURE TS orchestrator (v1.1 plan,
 * "Export"; M2b). Runs inside the app webview (Swift invokes it through the
 * renderer bundle via `callAsyncJavaScript`) so the inlining/sanitizing logic is
 * never duplicated in Swift. No DOM, no window, no network: everything is string
 * work over renderer/viewer/KaTeX/Mermaid-emitted markup.
 *
 * Input: the captured post-Mermaid/post-KaTeX pane HTML (`prepareExportHTML`),
 * the raw stylesheet parts, and a Swift-built `fontMap` of `data:` URIs for the
 * bundled KaTeX woff2 files. Output: ONE standalone document that
 *  - carries the locked CSP meta ({@link EXPORT_CSP}) and zero `<script>`s,
 *  - inlines base + KaTeX (fonts → data:) + theme + sanitized custom CSS,
 *  - keeps `data:`/`mdpreview-asset:`/local image refs for the Swift
 *    `AssetDataURIBuilder` pass (which re-inlines them as capped data: URIs),
 *    and replaces every REMOTE image with a styled placeholder,
 *  - ships Mermaid diagrams as sanitized inline SVG (no scripts, no event
 *    handlers, no foreignObject, no external refs).
 * Every degradation is collected into `warnings` for the post-export sheet.
 */
import {
  inlineStylesheets,
  rewriteFontFacesToDataUris,
  sanitizeCssForExport,
  stripViewerChrome,
  type StylesheetParts,
} from './inline'

/** The locked export CSP (plan, "Export (app-only)") — byte-exact, asserted in Swift too. */
export const EXPORT_CSP =
  "default-src 'none'; img-src data:; font-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

/** Styling for the degradation placeholders the pipeline may emit (own constant — safe CSS). */
export const EXPORT_PLACEHOLDER_CSS = `
.mdpreview-export-placeholder {
  display: inline-block;
  padding: 2px 8px;
  border: 1px dashed var(--md-border, #d1d9e0);
  border-radius: 4px;
  color: var(--md-fg-muted, #59636e);
  background: var(--md-surface, #f6f8fa);
  font-family: var(--md-font-mono, monospace);
  font-size: 0.85em;
}
`

export interface AssembleExportOptions {
  /** Captured pane outerHTML from `prepareExportHTML` (post-Mermaid, post-fonts). */
  bodyHtml: string
  /** Document title, HTML-escaped here. */
  title: string
  /** Raw stylesheet parts; `katexCss` is pre-font-rewrite (fonts inlined here via `fontMap`). */
  styles: StylesheetParts
  /** `fonts/X.woff2` (or basename) → `data:font/woff2;base64,…`, built by Swift from the bundle. */
  fontMap: Record<string, string>
}

export interface AssembledExport {
  html: string
  warnings: string[]
}

/* --------------------------------- helpers --------------------------------- */

function escapeHtmlText(text: string): string {
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}

/** Placeholder chip for a degraded element (name is escaped — it may come from content). */
function placeholder(name: string): string {
  return `<span class="mdpreview-export-placeholder">[image unavailable: ${escapeHtmlText(name)}]</span>`
}

/* ------------------------------ script stripping ---------------------------- */

/**
 * Remove every `<script>` element (paired or dangling). The renderer escapes `<`
 * in document text (`html:false`), so a literal `<script` can only be a REAL
 * element — this pattern cannot over-match escaped content. Each removal is a
 * warning: scripts are never legitimate in a capture, so any hit is surfaced.
 */
export function stripScripts(html: string): AssembledExport {
  const warnings: string[] = []
  let out = html.replace(/<script\b[^>]*>[\s\S]*?<\/script\s*>/gi, () => {
    warnings.push('removed unexpected <script> element')
    return ''
  })
  // Dangling open tag (malformed capture) — still never allowed to survive.
  out = out.replace(/<script\b[^>]*\/?>/gi, () => {
    warnings.push('removed unexpected <script> element')
    return ''
  })
  return { html: out, warnings }
}

/**
 * Elements that could fetch or re-scope a standalone file. `html:false` means
 * none can come from document text (a literal `<` is escaped), so any hit is
 * renderer-foreign and is dropped (open and close tags; inner text survives).
 */
const FORBIDDEN_ELEMENT_RE = /<\/?(?:iframe|object|embed|link|meta|base|form|frame|frameset)\b[^>]*>/gi

function stripForbiddenElements(html: string, warn: (msg: string) => void): string {
  return html.replace(FORBIDDEN_ELEMENT_RE, (tag) => {
    warn(`removed disallowed element: ${tag.slice(0, 40)}`)
    return ''
  })
}

/* ------------------------------ SVG sanitizing ------------------------------ */

/**
 * Sanitize ONE serialized `<svg>…</svg>` block (Mermaid output — its internal
 * markup is generated, never document text, so tag/attribute-scoped regexes are
 * safe here):
 *  - `<foreignObject>` subtrees removed (script/HTML smuggling hazard; Mermaid
 *    HTML labels live there — warned as a fidelity loss);
 *  - every `on*` event-handler attribute removed;
 *  - `href`/`xlink:href` values that are not fragment (`#…`) or `data:` refs
 *    are neutralized to `#` (no external/javascript: targets in an export);
 *  - embedded `<style>` text is passed through the export CSS sanitizer
 *    (`@import` dropped, non-`data:` `url()` neutralized).
 */
export function sanitizeSvgBlock(svg: string, warn: (msg: string) => void): string {
  let out = svg.replace(/<foreignObject\b[\s\S]*?<\/foreignObject\s*>/gi, () => {
    warn('Mermaid HTML label removed from exported diagram (foreignObject)')
    return ''
  })
  // Event handlers, in every quoting form (attribute-position only — inside a tag).
  out = out.replace(/\son[a-z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)/gi, '')
  // href / xlink:href: only fragment or data: refs survive.
  out = out.replace(
    /\s(href|xlink:href)\s*=\s*"([^"]*)"/gi,
    (whole, attr: string, value: string) => {
      const v = value.trim()
      if (v.startsWith('#') || /^data:/i.test(v)) return whole
      warn(`neutralized external SVG ${attr}: ${v.slice(0, 80)}`)
      return ` ${attr}="#"`
    },
  )
  return out
}

/** Sanitize every `<svg>` block in the body (Mermaid diagrams — see sanitizeSvgBlock). */
export function sanitizeMermaidSvgs(html: string): AssembledExport {
  const warnings: string[] = []
  const seen = new Set<string>()
  const warn = (msg: string): void => {
    if (!seen.has(msg)) {
      seen.add(msg)
      warnings.push(msg)
    }
  }
  const out = html.replace(/<svg\b[\s\S]*?<\/svg\s*>/gi, (block) => sanitizeSvgBlock(block, warn))
  return { html: out, warnings }
}

/** Sanitize inline `<style>` elements anywhere in the body (Mermaid injects one per SVG). */
function sanitizeBodyStyles(html: string, warn: (target: string) => void): string {
  return html.replace(
    /(<style\b[^>]*>)([\s\S]*?)(<\/style\s*>)/gi,
    (_whole, open: string, css: string, close: string) =>
      `${open}${sanitizeCssForExport(css, warn)}${close}`,
  )
}

/* ------------------------------ image handling ------------------------------ */

/** A remote (fetchable-over-network) URL: explicit remote scheme or protocol-relative. */
const REMOTE_URL_RE = /^(?:(?:https?|ftp|ftps|ws|wss):)?\/\//i

/**
 * Replace every REMOTE `<img>` with a styled placeholder (a standalone file must
 * never fetch), and drop `srcset` from surviving tags (it can smuggle remote
 * candidates past a src-only check). `data:` and `mdpreview-asset:`/local refs
 * are KEPT — the Swift `AssetDataURIBuilder` pass re-inlines them as capped
 * `data:` URIs (and placeholders anything it cannot). Tag-scoped regexes on
 * renderer-emitted markup (double-quoted, entity-escaped attributes).
 */
export function replaceRemoteImages(html: string): AssembledExport {
  const warnings: string[] = []
  const out = html.replace(/<img\b[^>]*>/gi, (tag) => {
    const src = /\ssrc\s*=\s*"([^"]*)"/i.exec(tag)?.[1] ?? ''
    const alt = /\salt\s*=\s*"([^"]*)"/i.exec(tag)?.[1] ?? ''
    const name = alt.trim() || src.split(/[/\\]/).pop() || 'unresolved'
    if (REMOTE_URL_RE.test(src.trim())) {
      warnings.push(`remote image not exported: ${src.slice(0, 120)}`)
      return placeholder(name)
    }
    return tag.replace(/\ssrcset\s*=\s*"[^"]*"/gi, '')
  })
  return { html: out, warnings }
}

/* -------------------------------- assembly ---------------------------------- */

/**
 * Mirrors the viewer's `needsKatexCss`: the (large, font-carrying) KaTeX sheet is
 * inlined only when the capture actually contains KaTeX markup.
 */
export function bodyNeedsKatexCss(bodyHtml: string): boolean {
  return bodyHtml.includes('class="katex')
}

/**
 * Assemble the final standalone document. Pipeline order:
 *  1. strip viewer chrome + `data-source-*` (existing helpers);
 *  2. sanitize Mermaid SVGs, inline `<style>`s, forbidden elements, remote images;
 *  3. strip-and-warn any `<script>` (must already be absent — zero-script invariant);
 *  4. inline the ordered stylesheets (KaTeX fonts → data: via `fontMap`; KaTeX
 *     omitted entirely for math-free captures);
 *  5. emit doctype + `<head>` with the locked CSP meta + `<style>` + body.
 */
export function assembleExportHTML(opts: AssembleExportOptions): AssembledExport {
  const warnings: string[] = []

  // --- body pipeline -------------------------------------------------------
  let body = stripViewerChrome(opts.bodyHtml)

  // A capture taken while the SOURCE surface was visible serializes the preview
  // pane with its `hidden` attribute — the export must never ship invisible.
  body = body.replace(/^(<[a-z][^>]*?)\shidden(?:="[^"]*")?([^>]*>)/i, '$1$2')

  const svg = sanitizeMermaidSvgs(body)
  body = svg.html
  warnings.push(...svg.warnings)

  const styleTargets = new Set<string>()
  body = sanitizeBodyStyles(body, (target) => {
    if (!styleTargets.has(target)) {
      styleTargets.add(target)
      warnings.push(`stylesheet url() not inlined: ${target}`)
    }
  })

  body = stripForbiddenElements(body, (msg) => warnings.push(msg))

  const images = replaceRemoteImages(body)
  body = images.html
  warnings.push(...images.warnings)

  const scripts = stripScripts(body)
  body = scripts.html
  warnings.push(...scripts.warnings)

  // --- stylesheet pipeline --------------------------------------------------
  let katexCss: string | undefined
  if (opts.styles.katexCss && bodyNeedsKatexCss(body)) {
    const fonts = rewriteFontFacesToDataUris(opts.styles.katexCss, opts.fontMap)
    katexCss = fonts.css
    warnings.push(...fonts.warnings)
  }
  const sheet = inlineStylesheets({
    baseCss: `${opts.styles.baseCss}\n${EXPORT_PLACEHOLDER_CSS}`,
    katexCss,
    themeCss: opts.styles.themeCss,
    customCss: opts.styles.customCss,
  })
  warnings.push(...sheet.warnings)

  // --- document -------------------------------------------------------------
  const html = [
    '<!DOCTYPE html>',
    '<html lang="en">',
    '<head>',
    '<meta charset="utf-8">',
    `<meta http-equiv="Content-Security-Policy" content="${EXPORT_CSP}">`,
    '<meta name="viewport" content="width=device-width, initial-scale=1">',
    `<title>${escapeHtmlText(opts.title)}</title>`,
    sheet.html,
    '</head>',
    '<body class="mdpreview-export">',
    `<main id="mdpreview-root">${body}</main>`,
    '</body>',
    '</html>',
    '',
  ].join('\n')

  return { html, warnings }
}
