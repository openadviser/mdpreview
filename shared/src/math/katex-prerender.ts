/**
 * KaTeX pre-render markdown-it plugin (Agent-Math).
 *
 * Math is rendered entirely at generation time: every TeX span is replaced by
 * `katex.renderToString(...)`. KaTeX runs once during the single render pass
 * (webview on Path A, JSC on Path B); no post-first-paint typesetting. Pure (no
 * DOM, no network) — runs identically in the WKWebView (Path A) and JavaScriptCore
 * (Path B).
 *
 * Untrusted-input hardening (R2-H): every render sets `trust:false`,
 * `strict:"warn"`, `throwOnError:false`, a bounded `maxExpand` (caps macro
 * expansion bombs) and a `maxSize` cap, and carries NO persistent macros across
 * documents (a fresh options object every call; `globalGroup` left default-false).
 * Adversarial CPU caps (R18/F2): the delimiter scan is BOUNDED — the closing
 * marker is searched at most `MAX_INLINE_MATH_SPAN` characters past the opener
 * (and never across a newline), so a line of unmatched openers can't trigger an
 * O(n²) end-of-line rescan per opener. An inline span longer than that window is
 * left as text; block math is additionally capped by a line + char budget; and
 * TeX source longer than `MAX_TEX_SOURCE` degrades to a styled fallback WITHOUT
 * invoking KaTeX at all.
 *
 * Delimiters (gated by `settings.mathDelimiters`):
 *   `$…$`     inline      (guarded against `$`-currency false positives, §4.3)
 *   `$$…$$`   display     (inline on a line, or a multi-line block)
 *   `\(…\)`   inline
 *   `\[…\]`   display     (inline on a line, or a multi-line block)
 *   ```math   display     (fenced block)
 */
import MarkdownIt from 'markdown-it'
import katex from 'katex'
import type { KatexOptions } from 'katex'
import type { RenderSettings } from '../bridge/host-contract'

// Derive the rule-state types from markdown-it's public ruler API so we avoid
// coupling to the package's internal type-definition file paths.
type InlineRuleFn = Parameters<MarkdownIt['inline']['ruler']['before']>[2]
type BlockRuleFn = Parameters<MarkdownIt['block']['ruler']['before']>[2]
type StateInline = Parameters<InlineRuleFn>[0]
type StateBlock = Parameters<BlockRuleFn>[0]

const CH_DOLLAR = 0x24
const CH_BACKSLASH = 0x5c
const CH_LPAREN = 0x28
const CH_LBRACKET = 0x5b
const CH_NEWLINE = 0x0a
const CH_0 = 0x30
const CH_9 = 0x39

/**
 * Adversarial CPU/output caps (R18/F2).
 *  - MAX_INLINE_MATH_SPAN: chars scanned past an inline opener while looking for a
 *    close. No match within the window ⇒ the opener is ordinary text. This bounds
 *    the per-opener work to O(MAX_INLINE_MATH_SPAN) so a long line of unmatched
 *    openers stays O(n), not O(n²).
 *  - MAX_BLOCK_MATH_LINES / MAX_BLOCK_MATH_CHARS: the multi-line block-math close
 *    search is bounded to this many lines / characters before the candidate is
 *    rejected (treated as ordinary content), so an unterminated `$$`/`\[` block
 *    can't scan an unbounded number of lines per opener.
 *  - MAX_TEX_SOURCE: chars of TeX source we will hand to KaTeX; longer sources
 *    degrade to a styled escaped-preview fallback with NO KaTeX invocation.
 */
const MAX_INLINE_MATH_SPAN = 1000
const MAX_BLOCK_MATH_LINES = 1000
const MAX_BLOCK_MATH_CHARS = 50_000
const MAX_TEX_SOURCE = 10_000

interface MathConfig {
  dollarSingle: boolean
  dollarDouble: boolean
  paren: boolean
  bracket: boolean
  fence: boolean
}

function buildConfig(settings: RenderSettings): MathConfig {
  const enabled = new Set(settings.mathDelimiters ?? [])
  return {
    dollarSingle: enabled.has('$'),
    dollarDouble: enabled.has('$$'),
    paren: enabled.has('\\('),
    bracket: enabled.has('\\['),
    fence: enabled.has('```math'),
  }
}

/* ------------------------------------------------------------------ helpers */

function escapeHtml(input: string): string {
  return input
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
}

function escapeAttr(input: string): string {
  return escapeHtml(input).replace(/"/g, '&quot;')
}

function isSpaceCode(code: number): boolean {
  // space, tab, NBSP, or NaN (out of range) all count as "not part of math".
  return Number.isNaN(code) || code === 0x20 || code === 0x09 || code === 0xa0
}

function matchesAt(src: string, pos: number, marker: string): boolean {
  if (pos + marker.length > src.length) return false
  for (let k = 0; k < marker.length; k++) {
    if (src.charCodeAt(pos + k) !== marker.charCodeAt(k)) return false
  }
  return true
}

/* ------------------------------------------------------------- currency guard */

/**
 * The `$`-currency guard, operating on absolute `src` coordinates. Decide whether
 * the `$` at `pos` OPENS an inline-math span. A lone `$` does NOT open math when it
 * is part of a `$`-price pattern (`$5`, `$10`), is `\$`-escaped, is immediately
 * followed by whitespace / end-of-line, is empty, or has no matching unescaped `$`
 * within `MAX_INLINE_MATH_SPAN` characters on the same line.
 *
 * The forward scan is BOUNDED to the window and stops at a newline, so it never
 * rescans to end-of-line per opener (F2). Backward checks are naturally bounded:
 * the backslash run stops at the first non-backslash (including a newline).
 */
function isMathOpenAt(src: string, pos: number): boolean {
  if (src.charCodeAt(pos) !== CH_DOLLAR) return false
  // Part of a `$$` run — handled by the display-math rules, never here.
  if (src.charCodeAt(pos + 1) === CH_DOLLAR) return false
  if (src.charCodeAt(pos - 1) === CH_DOLLAR) return false

  // Escaped `\$`? Count the run of preceding backslashes; odd ⇒ escaped.
  let backslashes = 0
  for (let i = pos - 1; i >= 0 && src.charCodeAt(i) === CH_BACKSLASH; i--) backslashes++
  if (backslashes % 2 === 1) return false

  const next = src.charCodeAt(pos + 1)
  // Trailing lone `$`, or `$ ` — not an opener.
  if (isSpaceCode(next)) return false
  // Price pattern: `$` immediately followed by a digit ⇒ currency, not math.
  if (next >= CH_0 && next <= CH_9) return false

  // Find the next unescaped `$` within the bounded window on this line.
  const scanEnd = Math.min(src.length, pos + 1 + MAX_INLINE_MATH_SPAN)
  let j = pos + 1
  while (j < scanEnd) {
    const c = src.charCodeAt(j)
    if (c === CH_NEWLINE) return false // inline math never crosses a line
    if (c === CH_BACKSLASH) {
      j += 2
      continue
    }
    if (c === CH_DOLLAR) break
    j++
  }
  if (j >= scanEnd || src.charCodeAt(j) !== CH_DOLLAR) return false // unmatched within window
  // A space right before the closing `$` reads as prose, not a math close.
  if (isSpaceCode(src.charCodeAt(j - 1))) return false
  // Span must be non-empty / plausible. Slice is bounded by the window.
  if (src.slice(pos + 1, j).trim().length === 0) return false

  return true
}

/**
 * Public, unit-testable form of the currency guard: a single line plus the index
 * of a `$` within it. Internally bounded to `MAX_INLINE_MATH_SPAN`.
 */
export function isMathOpen(line: string, pos: number): boolean {
  return isMathOpenAt(line, pos)
}

/* ----------------------------------------------------------------- rendering */

function renderKatex(tex: string, displayMode: boolean): string {
  const source = tex.trim()
  if (source.length === 0) return ''
  // R18: refuse to render pathologically large TeX source — show a styled,
  // escaped preview instead of letting KaTeX chew on it.
  if (source.length > MAX_TEX_SOURCE) {
    const cls = displayMode ? 'katex-error katex-error-display' : 'katex-error'
    const preview = escapeHtml(source.slice(0, 120))
    return `<span class="${cls}" title="math source exceeds ${MAX_TEX_SOURCE} characters">${preview}…</span>`
  }
  const options: KatexOptions = {
    displayMode,
    throwOnError: false,
    errorColor: '#cc0000',
    trust: false,
    strict: 'warn',
    maxExpand: 1000,
    maxSize: 50,
    output: 'htmlAndMathml',
  }
  try {
    return katex.renderToString(source, options)
  } catch (err) {
    // throwOnError:false renders most parse errors inline, but hard limits
    // (maxExpand / maxSize) can still throw — degrade to the escaped source.
    const message = err instanceof Error ? err.message : String(err)
    const cls = displayMode ? 'katex-error katex-error-display' : 'katex-error'
    return `<span class="${cls}" title="${escapeAttr(message)}">${escapeHtml(source)}</span>`
  }
}

/* --------------------------------------------------------------- inline rules */

/** Single `$…$`: applies the currency guard, bounded scan within the line (F2). */
function scanDollarInline(state: StateInline, silent: boolean): boolean {
  const { src } = state
  const pos = state.pos
  if (!isMathOpenAt(src, pos)) return false

  // Locate the closing `$` within the bounded window (the guard already proved
  // one exists there), in src coordinates, skipping `\$`.
  const scanEnd = Math.min(src.length, pos + 1 + MAX_INLINE_MATH_SPAN)
  let j = pos + 1
  let closePos = -1
  while (j < scanEnd) {
    const c = src.charCodeAt(j)
    if (c === CH_NEWLINE) break
    if (c === CH_BACKSLASH) {
      j += 2
      continue
    }
    if (c === CH_DOLLAR) {
      closePos = j
      break
    }
    j++
  }
  if (closePos < 0) return false

  if (!silent) {
    const token = state.push('math_inline', 'math', 0)
    token.markup = '$'
    token.content = src.slice(pos + 1, closePos)
  }
  state.pos = closePos + 1
  return true
}

/**
 * Paired-marker inline math on a single line (`$$…$$`, `\(…\)`, `\[…\]`). The
 * close search is BOUNDED to `MAX_INLINE_MATH_SPAN` past the opener and stops at a
 * newline, so an unmatched opener costs O(MAX_INLINE_MATH_SPAN), not O(line) (F2).
 */
function scanPairedInline(
  state: StateInline,
  silent: boolean,
  open: string,
  close: string,
  displayMode: boolean,
): boolean {
  const { src } = state
  const pos = state.pos
  const contentStart = pos + open.length
  const scanEnd = Math.min(src.length, contentStart + MAX_INLINE_MATH_SPAN)

  // Reject runs of unmatched openers with a native character search before
  // walking escapes. A two-character closer can start at scanEnd - 1.
  if (!src.slice(contentStart, scanEnd + 1).includes(close[1])) return false

  let j = contentStart
  let closePos = -1
  while (j < scanEnd) {
    const c = src.charCodeAt(j)
    if (c === CH_NEWLINE) break // inline paired math stays on one line
    // Check the close BEFORE the escape-skip so backslash-delimited closes
    // (`\)`, `\]`) are not mistaken for an escape sequence.
    if (matchesAt(src, j, close)) {
      closePos = j
      break
    }
    if (c === CH_BACKSLASH) {
      j += 2
      continue
    }
    j++
  }
  if (closePos < 0) return false // unmatched within the window ⇒ ordinary text

  const content = src.slice(contentStart, closePos)
  if (content.trim().length === 0) return false

  if (!silent) {
    const token = state.push(displayMode ? 'math_block' : 'math_inline', 'math', 0)
    token.markup = open
    token.content = content
  }
  state.pos = closePos + close.length
  return true
}

function makeInlineRule(cfg: MathConfig) {
  return function inlineMath(state: StateInline, silent: boolean): boolean {
    const code = state.src.charCodeAt(state.pos)

    if (code === CH_DOLLAR) {
      if (state.src.charCodeAt(state.pos + 1) === CH_DOLLAR) {
        if (!cfg.dollarDouble) return false
        return scanPairedInline(state, silent, '$$', '$$', true)
      }
      if (!cfg.dollarSingle) return false
      return scanDollarInline(state, silent)
    }

    if (code === CH_BACKSLASH) {
      const next = state.src.charCodeAt(state.pos + 1)
      if (next === CH_LPAREN) {
        if (!cfg.paren) return false
        return scanPairedInline(state, silent, '\\(', '\\)', false)
      }
      if (next === CH_LBRACKET) {
        if (!cfg.bracket) return false
        return scanPairedInline(state, silent, '\\[', '\\]', true)
      }
    }

    return false
  }
}

/* ---------------------------------------------------------------- block rule */

function makeBlockRule(cfg: MathConfig) {
  return function blockMath(
    state: StateBlock,
    startLine: number,
    endLine: number,
    silent: boolean,
  ): boolean {
    const src = state.src
    const startPos = state.bMarks[startLine] + state.tShift[startLine]
    const firstEnd = state.eMarks[startLine]

    // Identify the opener from its marker chars only — NO full-line slice yet, so a
    // pathologically long opener line can't force unbounded work before the budget check.
    let open: string
    let close: string
    if (cfg.dollarDouble && matchesAt(src, startPos, '$$')) {
      open = '$$'
      close = '$$'
    } else if (cfg.bracket && matchesAt(src, startPos, '\\[')) {
      open = '\\['
      close = '\\]'
    } else {
      return false
    }

    // H1: enforce the block char budget from POSITIONS before slicing. If the opener line
    // alone exceeds the budget, treat it as not-math (degrade gracefully) instead of
    // slicing/scanning the whole line — this also bounds the same-line close search below
    // to a window of at most MAX_BLOCK_MATH_CHARS from the opener.
    if (firstEnd - startPos > MAX_BLOCK_MATH_CHARS) return false

    const contentStart = startPos + open.length
    const afterOpen = src.slice(contentStart, firstEnd) // bounded by the budget check above
    let content: string
    let lastLine = startLine

    const sameLineClose = afterOpen.indexOf(close)
    if (sameLineClose >= 0) {
      // Single-line block: the close must end the line (only trailing space).
      if (afterOpen.slice(sameLineClose + close.length).trim().length !== 0) return false
      content = afterOpen.slice(0, sameLineClose)
    } else {
      const parts: string[] = [afterOpen]
      let found = false
      // F2/H1: bound the multi-line close search by a line AND a character budget, both
      // checked from `bMarks`/`eMarks` POSITIONS *before* each slice, so an unterminated
      // `$$`/`\[` block can't scan (or even slice) the rest of the document.
      const scanEndLine = Math.min(endLine, startLine + 1 + MAX_BLOCK_MATH_LINES)
      let charBudget = afterOpen.length
      for (lastLine = startLine + 1; lastLine < scanEndLine; lastLine++) {
        const lineStart = state.bMarks[lastLine]
        const lineEnd = state.eMarks[lastLine]
        charBudget += lineEnd - lineStart + 1
        if (charBudget > MAX_BLOCK_MATH_CHARS) return false
        const lineStr = src.slice(lineStart, lineEnd)
        const closeIdx = lineStr.indexOf(close)
        if (closeIdx >= 0) {
          if (lineStr.slice(closeIdx + close.length).trim().length !== 0) return false
          parts.push(lineStr.slice(0, closeIdx))
          found = true
          break
        }
        parts.push(lineStr)
      }
      if (!found) return false
      content = parts.join('\n')
    }

    if (silent) return true

    state.line = lastLine + 1
    const token = state.push('math_block', 'math', 0)
    token.block = true
    token.markup = open
    token.content = content.trim()
    token.map = [startLine, state.line]
    return true
  }
}

/* ------------------------------------------------------------------- install */

/**
 * Install the math inline/block rules and renderers on a markdown-it instance.
 * Only the delimiters enabled in `settings.mathDelimiters` are wired up.
 */
export function applyMath(md: MarkdownIt, settings: RenderSettings): void {
  const cfg = buildConfig(settings)

  const anyInline = cfg.dollarSingle || cfg.dollarDouble || cfg.paren || cfg.bracket
  if (anyInline) {
    md.inline.ruler.before('escape', 'mdpreview_math_inline', makeInlineRule(cfg))
  }

  if (cfg.dollarDouble || cfg.bracket) {
    md.block.ruler.before('fence', 'mdpreview_math_block', makeBlockRule(cfg), {
      alt: ['paragraph', 'reference', 'blockquote', 'list'],
    })
  }

  md.renderer.rules.math_inline = (tokens, idx) => renderKatex(tokens[idx].content, false)
  md.renderer.rules.math_block = (tokens, idx) => renderKatex(tokens[idx].content, true) + '\n'

  if (cfg.fence) {
    const original = md.renderer.rules.fence
    md.renderer.rules.fence = (tokens, idx, options, env, self) => {
      const token = tokens[idx]
      const info = token.info ? token.info.trim().split(/\s+/g)[0] : ''
      if (info === 'math') {
        return renderKatex(token.content, true) + '\n'
      }
      if (original) return original(tokens, idx, options, env, self)
      return self.renderToken(tokens, idx, options)
    }
  }
}
