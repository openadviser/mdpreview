/**
 * Sibling-asset reference normalization, discovery, and inline URL rewriting
 * (IMPLEMENTATION_PLAN §7).
 *
 * This module normalizes references and rewrites local <img src>/embeds either to
 * a validated, size-capped `data:image/…` URI taken from the host-supplied
 * `assetMap` (the MAS / no-broad-read fallback path) or, when no map entry exists,
 * to the `mdpreview-asset://<token>/<encoded-normalized-ref>` scheme (the primary
 * path). It does NOT enforce the security boundary — absolute paths and `../`
 * parent-escapes are normalized and passed through UNCHANGED; the native host
 * (Swift AssetResolver + scheme handler) is the sole authority that confines reads
 * to the document/vault root, resolves symlinks, etc.
 *
 * http(s) URLs are always left untouched. `data:` URLs are validated: only
 * `data:image/<type>;base64,…` within the per-image and per-document byte caps
 * survive; anything else is replaced with a styled placeholder (R11) to keep a
 * malicious doc from blowing up WebContent memory.
 *
 * Pure: no DOM, no window, no network.
 */
import type { FlavorProfile } from '../bridge/host-contract'

const IMAGE_EXT_RE = /\.(png|jpe?g|gif|svg|webp|bmp|ico|avif|tiff?|heic|heif)$/i

/** Markdown image: `![alt](url "title")`, url optionally wrapped in <...>. */
const MD_IMAGE_RE =
  /!\[[^\]]*\]\(\s*(<[^>]*>|[^)\s]+)(?:\s+(?:"[^"]*"|'[^']*'|\([^)]*\)))?\s*\)/g

/** Obsidian embed: `![[target#heading|alias]]` — capture the target path only. */
const OBSIDIAN_EMBED_RE = /!\[\[([^\]#|]+)(?:#[^\]|]*)?(?:\|[^\]]*)?\]\]/g

/**
 * Reference-style image use: `![alt][label]`, `![label][]`, or shortcut `![label]`.
 * Group 1 is the bracket text, optional group 2 is the explicit label. We reject
 * the inline form (`![alt](…)`) by peeking at the char following the match.
 */
const REF_IMAGE_RE = /!\[([^\]]*)\](?:\[([^\]]*)\])?/g

/**
 * Link reference definition: `[label]: destination "title"` with up to 3 leading
 * spaces. Destination may be `<…>`-wrapped. (Multiline; one per line.)
 */
const LINK_REF_DEF_RE = /^ {0,3}\[([^\]\n]+)\]:[ \t]*(<[^>\n]*>|\S+)/gm

/** Local <img src="…"> (single- or double-quoted). The `[^>]*?\s` prefix requires real
 * whitespace before `src`, so `data-src`/`srcset`/quoted "data-src" text never match. */
const IMG_SRC_RE = /<img\b([^>]*?\s)src\s*=\s*("([^"]*)"|'([^']*)')([^>]*)>/gi

/** Only `data:image/<type>;base64,<payload>` is allowed (R11). */
const DATA_IMAGE_RE = /^data:image\/[a-z0-9.+-]+;base64,[a-z0-9+/=\s]*$/i

/**
 * Per-render authority token shape (F6). The bridge validator
 * ({@link validateRenderRequest} in viewer-entry) rejects malformed tokens up front,
 * but this module interpolates the token straight into an `<img src>` URL, so we
 * defensively re-check it here: a token of this exact charset cannot carry a quote,
 * angle bracket, or whitespace that would break out of the attribute context.
 */
const RENDER_TOKEN_RE = /^[a-z0-9-]{16,128}$/

/** True iff `token` matches the locked per-render token charset/length (F6). */
export function isValidRenderToken(token: string): boolean {
  return RENDER_TOKEN_RE.test(token)
}

/** Per-image cap on the data: URI string (≈ bytes; base64 is ASCII). */
export const MAX_DATA_URI_BYTES = 2_000_000
/** Per-document cap summed across every inlined data: URI. */
export const MAX_TOTAL_DATA_URI_BYTES = 8_000_000

export function normalizeRef(ref: string): string {
  let r = ref.trim()

  // Percent-decode (best-effort): malformed escapes keep the original text.
  try {
    r = decodeURIComponent(r)
  } catch {
    /* keep as-is */
  }

  // Strip leading `./` segments.
  while (r.startsWith('./')) {
    r = r.slice(2)
  }

  // Collapse interior `/./`.
  r = r.replace(/\/\.\//g, '/')

  // Collapse redundant slash runs WITHOUT a lookbehind assertion (Safari 16 /
  // macOS-13 JSC may fail to parse lookbehind, which esbuild does NOT transpile
  // away — R8). Peel a leading `scheme://` prefix and collapse `/{2,}` only in the
  // remainder.
  const scheme = /^[A-Za-z][A-Za-z0-9+.-]*:\/\//.exec(r)
  if (scheme) {
    r = scheme[0] + r.slice(scheme[0].length).replace(/\/{2,}/g, '/')
  } else {
    r = r.replace(/\/{2,}/g, '/')
  }

  return r
}

export function extractAssetRefs(markdown: string, profile: FlavorProfile): string[] {
  const refs: string[] = []
  const seen = new Set<string>()

  const add = (raw: string): void => {
    if (isRemoteOrData(raw)) return
    const normalized = normalizeRef(raw)
    if (normalized === '' || seen.has(normalized)) return
    seen.add(normalized)
    refs.push(normalized)
  }

  // Inline images: `![alt](url)`.
  for (const m of markdown.matchAll(MD_IMAGE_RE)) {
    add(unwrapAngle(m[1]))
  }

  if (profile.obsidian) {
    for (const m of markdown.matchAll(OBSIDIAN_EMBED_RE)) {
      const target = m[1].trim()
      // Only image embeds resolve to assets; `![[Note]]` transclusions do not.
      if (IMAGE_EXT_RE.test(target)) {
        add(target)
      }
    }
  }

  // Reference-style images: `![alt][label]` / `![label][]` / `![label]`, resolved
  // against the document's link reference definitions (R9).
  const defs = collectLinkRefDefs(markdown)
  if (defs.size > 0) {
    for (const m of markdown.matchAll(REF_IMAGE_RE)) {
      const after = markdown[m.index! + m[0].length]
      if (after === '(') continue // inline image — already handled above.
      const explicit = m[2]
      const label = explicit !== undefined && explicit.trim() !== '' ? explicit : m[1]
      const dest = defs.get(normalizeLabel(label))
      if (dest !== undefined) add(dest)
    }
  }

  return refs
}

/**
 * Rewrite local `<img src>` URLs for one render.
 *
 *  - http(s) / protocol-relative `//` → left untouched.
 *  - `data:` → validated as `data:image/…;base64,…` and size-capped; oversized or
 *    non-image data URIs become a styled placeholder (R11).
 *  - local sibling ref → a validated `assetMap` data URI when available (R9
 *    fallback path), else `mdpreview-asset://<token>/<encoded-normalized-ref>`.
 *
 * HTML attribute entities (`&amp;`, `&#x2f;`, `&#47;`, …) are decoded before
 * normalizing so the host resolves the real file (R10); the rewritten src is built
 * from URL-safe pieces (percent-encoded scheme path, or base64 data) so it needs no
 * re-encoding to remain attribute-safe.
 *
 * The `token` is interpolated into the `mdpreview-asset://<token>/…` authority. The
 * bridge already rejects malformed tokens, but defensively (F6) a token that fails the
 * locked charset is percent-encoded before interpolation so it can never break out of
 * the `src="…"` attribute; a conforming token is unreserved and passes through verbatim.
 */
export function rewriteAssetUrls(
  html: string,
  token: string,
  assetMap?: Record<string, string>,
): { html: string; refs: string[] } {
  const refs: string[] = []
  const seen = new Set<string>()
  const budget = { used: 0 }
  // Defense in depth: a conforming token is URL-unreserved so encoding is a no-op; a
  // non-conforming one is neutralized rather than interpolated raw (F6).
  const safeToken = isValidRenderToken(token) ? token : encodeURIComponent(token)

  const record = (normalized: string): void => {
    if (!seen.has(normalized)) {
      seen.add(normalized)
      refs.push(normalized)
    }
  }

  const out = html.replace(
    IMG_SRC_RE,
    (
      match: string,
      pre: string,
      _quoted: string,
      dq: string | undefined,
      sq: string | undefined,
      post: string,
    ): string => {
      const raw = dq !== undefined ? dq : sq
      if (raw === undefined) return match

      const decoded = decodeHtmlEntities(raw)

      // Remote refs are never local siblings — leave the original markup intact.
      if (isRemote(decoded)) return match

      // Inline data: URIs must be validated + capped.
      if (isData(decoded)) {
        return classifyDataUri(decoded, budget) === 'ok' ? match : oversizedPlaceholder()
      }

      // Local sibling reference.
      const normalized = normalizeRef(decoded)
      record(normalized)

      // Fallback path: inline the host-provided data URI when present and valid.
      // H2: read ONLY an OWN string-valued entry. A bare `assetMap[normalized]` can hit an
      // inherited member (`toString`, `constructor`, …) for a ref named like one, yielding a
      // non-string that throws inside classifyDataUri; guard with hasOwnProperty + a string
      // typecheck so such refs fall through to the mdpreview-asset:// scheme instead.
      if (assetMap && Object.prototype.hasOwnProperty.call(assetMap, normalized)) {
        const mapped = assetMap[normalized]
        if (typeof mapped === 'string') {
          const verdict = classifyDataUri(mapped, budget)
          if (verdict === 'ok') {
            return `<img${pre}src="${mapped}"${post}>`
          }
          if (verdict === 'oversized') {
            return oversizedPlaceholder()
          }
          // 'invalid' map entry → fall through to the scheme (primary path).
        }
      }

      const newSrc = `mdpreview-asset://${safeToken}/${encodeURIComponent(normalized)}`
      return `<img${pre}src="${newSrc}"${post}>`
    },
  )

  return { html: out, refs }
}

type DataUriVerdict = 'ok' | 'invalid' | 'oversized'

/**
 * Validate + size-account a `data:` URI. Returns 'invalid' for non-image / non-base64
 * data, 'oversized' when it exceeds the per-image or remaining per-document budget,
 * and 'ok' (charging the budget) otherwise.
 */
function classifyDataUri(uri: string, budget: { used: number }): DataUriVerdict {
  if (!DATA_IMAGE_RE.test(uri.trim())) return 'invalid'
  const size = uri.length
  if (size > MAX_DATA_URI_BYTES) return 'oversized'
  if (budget.used + size > MAX_TOTAL_DATA_URI_BYTES) return 'oversized'
  budget.used += size
  return 'ok'
}

/** Inert, styled stand-in for a disallowed or oversized image (R11). */
function oversizedPlaceholder(): string {
  return (
    '<span class="mdpreview-asset-placeholder" role="img" ' +
    'aria-label="Image exceeds size limit">[image too large]</span>'
  )
}

/** Build a normalized label → destination map from link reference definitions. */
function collectLinkRefDefs(markdown: string): Map<string, string> {
  const defs = new Map<string, string>()
  for (const m of markdown.matchAll(LINK_REF_DEF_RE)) {
    const label = normalizeLabel(m[1])
    if (label === '' || defs.has(label)) continue // first definition wins (CommonMark).
    defs.set(label, unwrapAngle(m[2].trim()))
  }
  return defs
}

/** CommonMark-ish label normalization: trim, collapse inner whitespace, case-fold. */
function normalizeLabel(label: string): string {
  return label.trim().replace(/\s+/g, ' ').toLowerCase()
}

/**
 * Decode the HTML entities that can appear in a serialized attribute value
 * (`&amp; &lt; &gt; &quot; &apos;` and numeric `&#..;` / `&#x..;`). Unknown named
 * entities are left verbatim. Used before normalizing a rewritten `src` (R10).
 */
function decodeHtmlEntities(s: string): string {
  if (s.indexOf('&') === -1) return s
  return s.replace(/&(#x[0-9a-f]+|#[0-9]+|[a-z][a-z0-9]*);/gi, (m, body: string): string => {
    if (body[0] === '#') {
      const hex = body[1] === 'x' || body[1] === 'X'
      const cp = parseInt(body.slice(hex ? 2 : 1), hex ? 16 : 10)
      if (!Number.isFinite(cp) || cp < 0 || cp > 0x10ffff) return m
      try {
        return String.fromCodePoint(cp)
      } catch {
        return m
      }
    }
    const named: Record<string, string> = {
      amp: '&',
      lt: '<',
      gt: '>',
      quot: '"',
      apos: "'",
    }
    const key = body.toLowerCase()
    return key in named ? named[key] : m
  })
}

/** http(s)/data URLs and protocol-relative `//` references are not local siblings. */
function isRemoteOrData(ref: string): boolean {
  const r = ref.trim()
  return /^https?:/i.test(r) || /^data:/i.test(r) || r.startsWith('//')
}

/** http(s) or protocol-relative `//` — addressed by the network, never a sibling. */
function isRemote(ref: string): boolean {
  const r = ref.trim()
  return /^https?:/i.test(r) || r.startsWith('//')
}

function isData(ref: string): boolean {
  return /^data:/i.test(ref.trim())
}

function unwrapAngle(url: string): string {
  if (url.startsWith('<') && url.endsWith('>')) {
    return url.slice(1, -1)
  }
  return url
}
