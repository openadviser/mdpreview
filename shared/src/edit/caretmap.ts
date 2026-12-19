/**
 * Caret-at-click-point mapping — PURE helpers (v1.2 plan B3). No DOM, no
 * window: the viewer hub does the `caretRangeFromPoint` probe and the
 * line-ish-ancestor walk, then calls these with plain strings/ordinals. No
 * markdown-grammar skipper (locked): rendered text vs source line are aligned
 * with a plain DP LCS; everything DOM-shaped arrives as structural fields
 * (tagName/className/ariaHidden), matching blockedit.ts's style.
 *
 * Fallback ladder (locked): within-line LCS → start of the resolved source
 * line → end of the textarea seed ({@link caretFallback}).
 */

/**
 * Inputs longer than this are truncated before the DP (both sides). The LCS
 * table is O(len²) cells — 500×500 ≈ 250k cell-ops sits inside the plan's
 * ≤60k-per-realistic-line budget headroom while making pathological single-line
 * documents (minified JSON pasted as prose) structurally incapable of jank.
 * Truncation only ever shortens, so every result stays in-bounds for the
 * ORIGINAL source line too.
 */
export const ALIGN_MAX_CHARS = 500

/**
 * Opaque atoms consume their whole span and are SKIPPED in the hub's visible
 * text walk: their rendered text has no per-character source correspondence
 * (KaTeX MathML, Mermaid SVG, images, wikilink/tag decorations) or is
 * intentionally invisible (`aria-hidden`). `code` is listed because inline
 * code's backticks vanish in render — the hub treats the whole code span as one
 * atom rather than letting the LCS guess inside it. Structural params, not an
 * Element: tagName (any case — DOM reports HTML tags uppercase, SVG lowercase),
 * the element's full className string (token-matched, never substring — a
 * user-content `class="taggy"` must not match `.tag`), and the literal
 * aria-hidden attribute value (null when absent; only exactly "true" hides).
 */
export function isOpaqueAtom(
  tagName: string,
  className: string,
  ariaHidden: string | null,
): boolean {
  const tag = tagName.toLowerCase()
  if (tag === 'svg' || tag === 'img' || tag === 'code') return true
  if (ariaHidden === 'true') return true
  for (const token of className.split(/\s+/)) {
    if (token === 'katex' || token === 'mermaid' || token === 'wikilink' || token === 'tag') {
      return true
    }
  }
  return false
}

/**
 * Resolve the clicked line-ish ordinal (nth li/td/p/h1–h6/br-run in the block,
 * DOM order == source order within a block) to a SEED LINE index, clamped.
 * Tolerant: rendering can drop or merge lines (lazy continuation, setext
 * underlines), so an overshooting ordinal clamps to the last line rather than
 * failing the ladder; invalid input (NaN/negative/fractional) clamps to 0.
 * Empty seeds resolve to 0 — {@link caretFallback} bounds the final offset.
 */
export function resolveSourceLineByOrdinal(seedLines: string[], lineOrdinal: number): number {
  if (seedLines.length === 0) return 0
  const last = seedLines.length - 1
  if (!Number.isFinite(lineOrdinal)) return 0
  const ordinal = Math.floor(lineOrdinal)
  if (ordinal < 0) return 0
  return Math.min(ordinal, last)
}

/** Word-char test for boundary snapping: letters/digits/underscore (Unicode-aware). */
function isWordChar(ch: string): boolean {
  return /[\p{L}\p{N}_]/u.test(ch)
}

/**
 * Snap `pos` to the nearest word boundary of `text` INSIDE `[lower, upper]`.
 * Boundaries are 0, text.length, and every word/non-word transition. Nearest
 * with ties broken LEFT keeps the projection monotone (two raw positions in the
 * same gap can never snap past each other); the window clamp keeps snapped
 * results between the neighbouring exact matches so monotonicity holds across
 * gap↔match seams too.
 */
function snapToWordBoundary(text: string, pos: number, lower: number, upper: number): number {
  let best = pos
  let bestDist = Number.POSITIVE_INFINITY
  const consider = (b: number) => {
    if (b < lower || b > upper) return
    const d = Math.abs(b - pos)
    // Strict `<` breaks ties toward the earlier boundary (monotone projection).
    if (d < bestDist) {
      bestDist = d
      best = b
    }
  }
  consider(0)
  for (let i = 1; i < text.length; i++) {
    if (isWordChar(text[i - 1]) !== isWordChar(text[i])) consider(i)
  }
  consider(text.length)
  // No boundary inside the window (mid-word window) → keep the clamped raw pos.
  return bestDist === Number.POSITIVE_INFINITY ? Math.min(Math.max(pos, lower), upper) : best
}

/**
 * Map a caret offset in the RENDERED visible line to an offset in the SOURCE
 * line via plain DP LCS + backtrace. Exact-match positions map directly; caret
 * positions inside unmatched gaps (markdown syntax the renderer consumed:
 * `**`, `[`, backticks) are ambiguous and snap to the nearest word boundary,
 * clamped between the neighbouring matches so the mapping stays monotone
 * non-decreasing in `visibleOffset` (property-asserted). Never throws; result
 * is always in `[0, sourceLine.length]`.
 */
export function alignWithinLine(
  visibleLine: string,
  sourceLine: string,
  visibleOffset: number,
): number {
  // Hard-cap before the O(len²) table; truncation only shortens, so bounds hold.
  const v = visibleLine.length > ALIGN_MAX_CHARS ? visibleLine.slice(0, ALIGN_MAX_CHARS) : visibleLine
  const s = sourceLine.length > ALIGN_MAX_CHARS ? sourceLine.slice(0, ALIGN_MAX_CHARS) : sourceLine
  const rawOffset = Number.isFinite(visibleOffset) ? Math.floor(visibleOffset) : 0
  const k = Math.min(Math.max(rawOffset, 0), v.length)
  // Identity fast path — the idempotence property, and the common case for
  // plain prose lines with no inline markup.
  if (v === s) return k
  if (v.length === 0 || s.length === 0) return 0

  const m = v.length
  const n = s.length
  // dp[i][j] = LCS length of v[i:] and s[j:], flattened row-major; Uint16 is
  // ample (lengths capped at ALIGN_MAX_CHARS).
  const width = n + 1
  const dp = new Uint16Array((m + 1) * width)
  for (let i = m - 1; i >= 0; i--) {
    for (let j = n - 1; j >= 0; j--) {
      dp[i * width + j] =
        v[i] === s[j]
          ? dp[(i + 1) * width + j + 1] + 1
          : Math.max(dp[(i + 1) * width + j], dp[i * width + j + 1])
    }
  }
  // Greedy forward backtrace → ascending matched pairs vi↔sj. Each match is
  // taken at the EARLIEST position where it still lies on an optimal path
  // (deterministic; pairs strictly increase in both coordinates), so rendered
  // text pairs with the first source occurrence — the caret lands where the
  // user reads, not on a later duplicate.
  const matchV: number[] = []
  const matchS: number[] = []
  let i = 0
  let j = 0
  while (i < m && j < n) {
    if (v[i] === s[j] && dp[i * width + j] === dp[(i + 1) * width + j + 1] + 1) {
      matchV.push(i)
      matchS.push(j)
      i++
      j++
    } else if (dp[i * width + j + 1] >= dp[(i + 1) * width + j]) {
      j++
    } else {
      i++
    }
  }

  if (matchV.length === 0) {
    // Nothing aligns (fully consumed syntax, e.g. rendered entity vs raw
    // `&amp;`): ambiguous everywhere — snap the raw offset within the whole line.
    return snapToWordBoundary(s, Math.min(k, n), 0, n)
  }

  // Caret exactly before a matched visible char → exactly before its source char.
  // Binary search for the first match with vi >= k.
  let lo = 0
  let hi = matchV.length
  while (lo < hi) {
    const mid = (lo + hi) >> 1
    if (matchV[mid] < k) lo = mid + 1
    else hi = mid
  }
  if (lo < matchV.length && matchV[lo] === k) return matchS[lo]

  // k sits in an unmatched gap. Interpolate from the previous match, clamped to
  // the next match's source position (or line end), then snap on ambiguity.
  const prevIdx = lo - 1
  const upper = lo < matchV.length ? matchS[lo] : n
  if (prevIdx < 0) {
    // Gap before the first match (leading consumed syntax like `**`).
    return snapToWordBoundary(s, Math.min(k, upper), 0, upper)
  }
  const lower = matchS[prevIdx] + 1 // strictly after the previous matched char
  const raw = Math.min(matchS[prevIdx] + (k - matchV[prevIdx]), upper)
  return snapToWordBoundary(s, Math.max(raw, lower), lower, upper)
}

/**
 * Character offset of `lineIndex`'s first char inside `seed` (the textarea
 * seed the hub sets `selectionStart` on). Companion glue for
 * {@link resolveSourceLineByOrdinal}: ordinal → line index → seed offset.
 * Clamped like the resolver; counts `\n` only (a `\r` stays part of its line —
 * seeds are CRLF-faithful, and an offset just after `\r` would render as a
 * phantom caret position).
 */
export function lineStartOffset(seed: string, lineIndex: number): number {
  if (!Number.isFinite(lineIndex) || lineIndex <= 0) return 0
  const target = Math.floor(lineIndex)
  let line = 0
  for (let i = 0; i < seed.length; i++) {
    if (seed.charCodeAt(i) === 10 /* \n */) {
      line++
      if (line === target) return i + 1
    }
  }
  return seed.length
}

/**
 * Final rung of the fallback ladder: when within-line alignment produced
 * nothing, place the caret at the resolved line's start; when even line
 * resolution failed (null), at the END of the seed — the least surprising
 * "just start typing" position for a whole-block edit. Always in
 * `[0, seed.length]`.
 */
export function caretFallback(seed: string, resolvedLineStartOffset: number | null): number {
  if (resolvedLineStartOffset === null || !Number.isFinite(resolvedLineStartOffset)) {
    return seed.length
  }
  return Math.min(Math.max(Math.floor(resolvedLineStartOffset), 0), seed.length)
}
