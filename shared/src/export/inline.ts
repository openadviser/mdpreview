/**
 * Export CSS/font inlining — PURE string helpers for the self-contained HTML
 * export (v1.1 plan, "Export"; M2b assembles them in Swift). No DOM, no window,
 * no network, no viewer imports (side-effect free — see ./strip). Export
 * invariants these helpers enforce on their OUTPUT: zero scripts, zero
 * `@import`, zero non-`data:` `url()` refs of ANY kind (absolute, protocol-
 * relative, and relative alike — a standalone file resolves nothing), and
 * nothing that can terminate the wrapping `<style>` element.
 */

export interface FontFaceRewrite {
  css: string
  /** One entry per DISTINCT `fonts/…` ref that could not be inlined. */
  warnings: string[]
}

/** A `url(fonts/…)` ref in any of its quoted forms (KaTeX CSS uses unquoted). */
const FONT_URL_RE = /url\(\s*(['"]?)(fonts\/[^'")]+?)\1\s*\)/g

/** One whole `@font-face { … }` rule (declaration blocks never nest braces). */
const FONT_FACE_RULE_RE = /@font-face\s*\{([^}]*)\}/gi

/** A `src` descriptor: the `src:` prefix (with surrounding whitespace) and its value. */
const SRC_DESCRIPTOR_RE = /^(\s*src\s*:\s*)([\s\S]*?)(\s*)$/i

/** Own-property, string-typed, actually-a-data-URI map lookup (never inherited). */
function lookupFont(fontMap: Record<string, string>, ref: string): string | null {
  for (const key of [ref, ref.slice('fonts/'.length)]) {
    if (Object.prototype.hasOwnProperty.call(fontMap, key)) {
      const value = fontMap[key]
      if (typeof value === 'string' && value.startsWith('data:')) return value
    }
  }
  return null
}

/**
 * Split `text` on `sep` at the top level only — never inside parentheses or
 * quoted strings, so a `data:font/woff2;base64,…` URI or a `format("a", "b")`
 * hint stays one piece.
 */
function splitTopLevel(text: string, sep: string): string[] {
  const parts: string[] = []
  let depth = 0
  let quote: string | null = null
  let start = 0
  for (let i = 0; i < text.length; i++) {
    const ch = text[i]
    if (quote !== null) {
      if (ch === '\\') i++
      else if (ch === quote) quote = null
      continue
    }
    if (ch === '"' || ch === "'") quote = ch
    else if (ch === '(') depth++
    else if (ch === ')') depth = Math.max(0, depth - 1)
    else if (ch === sep && depth === 0) {
      parts.push(text.slice(start, i))
      start = i + 1
    }
  }
  parts.push(text.slice(start))
  return parts
}

interface FontFaceOutcome {
  /** The rewritten rule body, or null when the whole rule must be dropped. */
  body: string | null
  /** `fonts/…` refs in this rule that had no inlinable map entry. */
  missing: string[]
  /** At least one `fonts/…` source was inlined as a `data:` URI. */
  inlined: boolean
}

/**
 * Rewrite one `@font-face` body source-by-source. Each `src` descriptor is a
 * comma-separated fallback list (`url(fonts/X.woff2) format("woff2"), url(…)
 * format("woff"), …`): an entry whose `fonts/…` ref resolves is rewritten to its
 * `data:` URI, an entry that cannot be inlined is dropped, and entries without a
 * `fonts/…` ref (e.g. `local(…)`) are left for the later passes. A descriptor
 * left with no entries is removed; the rule is dropped only when none of its
 * `src` descriptors keeps a source.
 */
function rewriteFontFaceBody(body: string, fontMap: Record<string, string>): FontFaceOutcome {
  const missing: string[] = []
  let inlined = false
  let hadSrc = false
  let keptSrc = false

  const declarations: string[] = []
  for (const declaration of splitTopLevel(body, ';')) {
    const match = SRC_DESCRIPTOR_RE.exec(declaration)
    if (!match) {
      declarations.push(declaration)
      continue
    }
    hadSrc = true
    const [, prefix, value, trailing] = match
    const kept: string[] = []
    for (const entry of splitTopLevel(value, ',')) {
      const trimmed = entry.trim()
      if (trimmed === '') continue
      let entryMissing = false
      let entryInlined = false
      const rewritten = trimmed.replace(FONT_URL_RE, (whole, _quote, ref: string) => {
        const dataUri = lookupFont(fontMap, ref)
        if (dataUri) {
          entryInlined = true
          return `url("${dataUri}")`
        }
        entryMissing = true
        missing.push(ref)
        return whole
      })
      if (entryMissing) continue // an alternate that cannot be inlined: drop it
      if (entryInlined) inlined = true
      kept.push(rewritten)
    }
    if (kept.length > 0) {
      keptSrc = true
      declarations.push(`${prefix}${kept.join(',')}${trailing}`)
    }
  }

  const dropRule = hadSrc && !keptSrc
  return { body: dropRule ? null : declarations.join(';'), missing, inlined }
}

/**
 * Replace every `url(fonts/X.woff2)` (any quoting) with the `data:` URI from
 * `fontMap` — keyed by the full ref (`fonts/X.woff2`) or its basename. A missing
 * (or non-`data:`) entry is NEVER left as a dangling `url(fonts/…)`:
 *
 *  - inside an `@font-face` `src` list, each source is handled separately: the
 *    un-inlinable alternates are dropped (KaTeX lists woff2, woff and ttf but
 *    only woff2 is bundled) and the rule keeps the sources that resolved. The
 *    WHOLE rule is removed only when no source survives — a face without a
 *    usable source is useless;
 *  - outside `@font-face` (e.g. a `cursor:` ref), the target is neutralized to
 *    the empty `url("data:,")`.
 *
 * One warning is collected per distinct missing ref for the export UI — except
 * for alternates of a face that already has an inlined source, which lose
 * nothing.
 */
export function rewriteFontFacesToDataUris(
  css: string,
  fontMap: Record<string, string>,
): FontFaceRewrite {
  const warnings: string[] = []
  const missing = new Set<string>()

  const warn = (ref: string): void => {
    if (!missing.has(ref)) {
      missing.add(ref)
      warnings.push(`font not inlined: ${ref}`)
    }
  }

  // Pass 1: @font-face rules, rewritten per source entry.
  let out = css.replace(FONT_FACE_RULE_RE, (rule, body: string) => {
    const outcome = rewriteFontFaceBody(body, fontMap)
    if (!outcome.inlined) outcome.missing.forEach(warn)
    if (outcome.body === null) return ''
    return `${rule.slice(0, rule.indexOf('{') + 1)}${outcome.body}}`
  })

  // Pass 2: fonts/ refs outside @font-face — inline when mapped, else neutralize.
  out = out.replace(FONT_URL_RE, (_whole, _quote, ref: string) => {
    const dataUri = lookupFont(fontMap, ref)
    if (dataUri) return `url("${dataUri}")`
    warn(ref)
    return 'url("data:,")'
  })

  return { css: out, warnings }
}

export interface StylesheetParts {
  baseCss: string
  /** Present only when the document has math (mirrors the viewer's KaTeX link). */
  katexCss?: string
  themeCss: string
  /** User custom CSS — inlined LAST so it wins the cascade (mirrors the viewer). */
  customCss?: string
}

export interface InlinedStylesheet {
  /** The single assembled `<style>…</style>` element. */
  html: string
  /** One entry per DISTINCT `url()` target that had to be neutralized. */
  warnings: string[]
}

/** ANY `url(<target>)` ref, quoted or not — everything a stylesheet could reference. */
const ANY_URL_RE = /url\(\s*(['"]?)([^'")]*)\1\s*\)/g

/**
 * Egress/breakout hardening applied to EVERY part (defense-in-depth — theme and
 * base CSS ship with the app, but custom CSS is user input):
 *  - `@import` rules are removed outright (they fetch);
 *  - EVERY remaining non-`data:` `url()` target — absolute, protocol-relative,
 *    AND relative (a relative ref in a standalone export file resolves
 *    against wherever the user saved it, i.e. never correctly and possibly
 *    somewhere surprising) — is neutralized to the empty `url("data:,")`,
 *    collecting one warning per distinct target;
 *  - every `<` becomes the CSS escape `\3c ` so no payload can close the
 *    `</style>` element and smuggle markup (scripts) into the export.
 * Exported for assemble.ts, which applies the same pass to inline `<style>`
 * elements captured in the body (Mermaid injects one per SVG).
 */
export function sanitizeCssForExport(css: string, warn: (target: string) => void): string {
  let out = css.replace(/@import\b[^;]*(;|$)/gi, '')
  out = out.replace(ANY_URL_RE, (whole, _quote, target: string) => {
    if (/^data:/i.test(target.trim())) return whole
    warn(target)
    return 'url("data:,")'
  })
  return out.replace(/</g, '\\3c ')
}

/**
 * Assemble the export stylesheet: one `<style>` element, parts in cascade order
 * base → KaTeX → theme → custom (custom LAST so it always wins, mirroring the
 * viewer's live cascade). Empty/absent parts are omitted. Fonts must already be
 * inlined (rewriteFontFacesToDataUris) — any `url()` still non-`data:` here is
 * neutralized and warned about.
 */
export function inlineStylesheets(parts: StylesheetParts): InlinedStylesheet {
  const warnings: string[] = []
  const seen = new Set<string>()
  const warn = (target: string): void => {
    if (!seen.has(target)) {
      seen.add(target)
      warnings.push(`stylesheet url() not inlined: ${target}`)
    }
  }
  const ordered = [parts.baseCss, parts.katexCss ?? '', parts.themeCss, parts.customCss ?? '']
  const body = ordered
    .filter((css) => css.trim().length > 0)
    .map((css) => sanitizeCssForExport(css, warn))
    .join('\n')
  return { html: `<style>\n${body}\n</style>`, warnings }
}

/**
 * Viewer-chrome stripping for captured preview HTML — DELEGATED to the canonical
 * P0.4 stripper in `./strip` (re-exported here because assemble.ts imports from
 * THIS module). The pre-P0.4 local implementation was dropped: it matched the
 * block-editor textarea class only as the WHOLE attribute value, so a committed
 * ghost (`class="mdpreview-block-editor mdpreview-ghost"`, plan A2) escaped it
 * and leaked raw markdown draft text into exports; the canonical stripper
 * token-matches the class and also drops the v1.2 editing-lifecycle attribute
 * litter (`tabindex="-1"`, `aria-busy`, `data-entry`).
 */
export { stripViewerChrome } from './strip'
