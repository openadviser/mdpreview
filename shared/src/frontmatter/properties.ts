/**
 * Frontmatter parsing + Properties-panel rendering (IMPLEMENTATION_PLAN §4.6).
 *
 * Pure: no DOM, no window, no network — runs identically in WKWebView and JSC.
 * A leading `--- … ---` YAML block is split off and parsed with js-yaml using a
 * safe schema (CORE_SCHEMA — no `!!js/*`, no implicit `!!timestamp` Date objects),
 * then normalized into a bounded, JSON-safe tree (R14): anchors/aliases that form
 * cycles are broken, depth / key-count / array-length / scalar-length are capped,
 * Dates collapse to ISO strings, and any value JSC's bridge can't serialize is
 * replaced with a placeholder. Malformed YAML leaves the body untouched and yields
 * `properties: null` (the safer default, §4.2 — never reinterpret an ambiguous
 * leading `---` as an `<hr>` here).
 */
import { CORE_SCHEMA, load } from 'js-yaml'
import type { FrontmatterMode } from '../bridge/host-contract'

export interface FrontmatterSplit {
  /** Markdown body with the leading frontmatter block removed (unchanged when none/malformed). */
  body: string
  /** Normalized, JSON-safe key/value model, or null when absent / malformed / not a mapping. */
  properties: Record<string, unknown> | null
  /** The raw matched frontmatter block (including `---` fences), or '' when none. */
  raw: string
  /**
   * 0-based FULL-DOCUMENT line number where `body` starts — the number of source lines
   * the frontmatter block consumed (0 whenever `body` is the unchanged original). The
   * pipeline passes this to markdown-it via `env.sourceLineOffset` so `data-source-*`
   * attributes carry the locked full-document line semantics (host-contract header).
   */
  bodyStartLine: number
}

/**
 * Bounds for the JSON-safe normalization. Anything beyond a cap is truncated or
 * replaced with a placeholder so a hostile / pathological frontmatter graph can
 * never stack-overflow `renderValue` or ship a non-serializable model over the bridge.
 */
export const FRONTMATTER_CAPS = {
  /** Maximum object/array nesting depth before values collapse to a placeholder. */
  maxDepth: 8,
  /** Maximum own keys kept per mapping. */
  maxKeys: 100,
  /** Maximum elements kept per array. */
  maxArrayLength: 200,
  /** Maximum length of any scalar string (longer strings are truncated). */
  maxScalarLength: 4096,
  /** Maximum length of any mapping key (longer keys are truncated). */
  maxKeyLength: 256,
  /**
   * GLOBAL cap on total emitted nodes (scalars + containers) across the WHOLE tree
   * (F3). A shared-alias YAML DAG re-expands on every path despite the per-node
   * depth/key caps; this budget is the global stop that bounds that fan-out.
   */
  maxNodes: 5000,
  /** GLOBAL cap on total emitted output characters (keys + scalar payloads) (F3). */
  maxOutputChars: 200_000,
} as const

const PLACEHOLDER_CIRCULAR = '[circular reference]'
const PLACEHOLDER_DEPTH = '[max depth exceeded]'
const PLACEHOLDER_UNSUPPORTED = '[unsupported value]'
const PLACEHOLDER_BUDGET = '[budget exceeded]'
const TRUNCATION_SUFFIX = '…'

/**
 * Keys that can poison `Object.prototype` (prototype pollution). They are never
 * copied into the model and the model is built on a null prototype (F3).
 */
const DANGEROUS_KEYS = new Set(['__proto__', 'constructor', 'prototype'])

/** Mutable, per-call normalization budget — the global stop for DAG fan-out (F3). */
interface NormalizeBudget {
  ancestry: WeakSet<object>
  nodes: number
  chars: number
}

function budgetExhausted(b: NormalizeBudget): boolean {
  return b.nodes >= FRONTMATTER_CAPS.maxNodes || b.chars >= FRONTMATTER_CAPS.maxOutputChars
}

/** A fresh null-prototype object so writing keys can never reach `Object.prototype`. */
function emptyModel(): Record<string, unknown> {
  return Object.create(null) as Record<string, unknown>
}

/**
 * Matches a leading YAML frontmatter block:
 *   ---\n <yaml?> \n---  (CRLF tolerant; the inner body is optional so `---\n---` parses).
 * Anchored at byte 0 so a mid-document `---` (or a bare `---` horizontal rule) never matches.
 */
const FRONTMATTER_RE = /^---[ \t]*\r?\n(?:([\s\S]*?)\r?\n)?---[ \t]*(?:\r?\n|$)/

export function splitFrontmatter(src: string): FrontmatterSplit {
  const match = FRONTMATTER_RE.exec(src)
  if (!match) {
    return { body: src, properties: null, raw: '', bodyStartLine: 0 }
  }

  const raw = match[0]
  const yamlText = match[1] ?? ''
  const body = src.slice(raw.length)

  let parsed: unknown
  try {
    // Keep the opening document marker: js-yaml 5 rejects an empty stream,
    // but an explicitly empty (or comment-only) document still parses as null.
    // Core retains YAML scalars like ~ and .inf without enabling timestamps.
    parsed = load('---\n' + yamlText, { schema: CORE_SCHEMA })
  } catch {
    // Malformed YAML — leave the document body unchanged (§4.6).
    return { body: src, properties: null, raw: '', bodyStartLine: 0 }
  }

  // Empty frontmatter (`---\n---`) parses to undefined/null → empty model.
  if (parsed == null) {
    return { body, properties: {}, raw, bodyStartLine: rawLineCount(raw) }
  }

  // Only a YAML mapping makes a Properties table; a top-level scalar/array is not one,
  // so we treat it like "no frontmatter" and keep the body unchanged.
  if (typeof parsed !== 'object' || Array.isArray(parsed)) {
    return { body: src, properties: null, raw: '', bodyStartLine: 0 }
  }

  return {
    body,
    properties: normalizeFrontmatter(parsed as Record<string, unknown>),
    raw,
    bodyStartLine: rawLineCount(raw),
  }
}

/**
 * Source lines consumed by the raw frontmatter block ( = the body's first
 * full-document line). CRLF-safe (counts `\n`); a block the regex matched at EOF
 * without a trailing newline still occupies its final line.
 */
function rawLineCount(raw: string): number {
  if (raw.length === 0) return 0
  const newlines = raw.match(/\n/g)?.length ?? 0
  return raw.endsWith('\n') ? newlines : newlines + 1
}

/**
 * Normalize an arbitrary parsed-YAML mapping into a bounded, JSON-safe tree.
 *
 * - Cycles (anchors/aliases or shared back-references) are broken with a WeakSet that
 *   tracks the *current ancestry path* (added on enter, removed on exit) so legitimate
 *   shared—but-acyclic—nodes still serialize.
 * - A GLOBAL node + character budget (F3) is the stop for a shared-alias YAML DAG:
 *   the WeakSet only catches ancestry cycles, so a DAG that fans out across sibling
 *   paths re-expands despite the per-node caps. Once the shared budget is spent every
 *   further value collapses to `[budget exceeded]` and the surrounding loops break,
 *   so total work and output stay O(maxNodes) / O(maxOutputChars) — no exponential
 *   blow-up. The output is a plain tree (each path produces fresh nodes), so the
 *   downstream renderer/serializer can never re-expand a shared subtree either.
 * - `__proto__`/`constructor`/`prototype` keys are dropped and the model is built on
 *   a null prototype, so a hostile mapping cannot pollute `Object.prototype` (F3).
 * - Depth, key-count, array-length, key-length and scalar-length are all capped.
 * - `Date` → ISO string; `bigint` → decimal string; non-finite numbers → null;
 *   symbols / functions / other exotic values → a `[unsupported value]` placeholder.
 */
export function normalizeFrontmatter(map: Record<string, unknown>): Record<string, unknown> {
  const budget: NormalizeBudget = { ancestry: new WeakSet<object>(), nodes: 0, chars: 0 }
  const result = normalizeValue(map, 0, budget)
  return isPlainObject(result) ? result : emptyModel()
}

function normalizeValue(value: unknown, depth: number, budget: NormalizeBudget): unknown {
  // GLOBAL budget guard — once spent, every value collapses in O(1) (F3).
  if (budgetExhausted(budget)) return PLACEHOLDER_BUDGET

  if (value === null || value === undefined) {
    budget.nodes++
    return null
  }

  const t = typeof value
  if (t === 'string') {
    const s = capString(value as string, FRONTMATTER_CAPS.maxScalarLength)
    budget.nodes++
    budget.chars += s.length
    return s
  }
  if (t === 'boolean') {
    budget.nodes++
    return value
  }
  if (t === 'number') {
    budget.nodes++
    const n = value as number
    if (!Number.isFinite(n)) return null
    budget.chars += String(n).length
    return n
  }
  if (t === 'bigint') {
    const s = capString(String(value), FRONTMATTER_CAPS.maxScalarLength)
    budget.nodes++
    budget.chars += s.length
    return s
  }
  if (value instanceof Date) {
    budget.nodes++
    if (Number.isNaN(value.getTime())) return PLACEHOLDER_UNSUPPORTED
    const s = formatDate(value)
    budget.chars += s.length
    return s
  }
  // symbol, function, and anything else non-object is not JSON-serializable.
  if (t !== 'object') {
    budget.nodes++
    return PLACEHOLDER_UNSUPPORTED
  }

  const obj = value as object
  if (depth >= FRONTMATTER_CAPS.maxDepth) return PLACEHOLDER_DEPTH
  if (budget.ancestry.has(obj)) return PLACEHOLDER_CIRCULAR

  budget.nodes++
  budget.ancestry.add(obj)
  try {
    if (Array.isArray(value)) {
      const limit = Math.min(value.length, FRONTMATTER_CAPS.maxArrayLength)
      const out: unknown[] = []
      for (let i = 0; i < limit; i++) {
        if (budgetExhausted(budget)) break
        out.push(normalizeValue(value[i], depth + 1, budget))
      }
      return out
    }

    const source = value as Record<string, unknown>
    const out = emptyModel()
    let count = 0
    for (const key of Object.keys(source)) {
      if (count >= FRONTMATTER_CAPS.maxKeys) break
      if (budgetExhausted(budget)) break
      // Reject prototype-pollution keys outright (F3).
      if (DANGEROUS_KEYS.has(key)) continue
      const safeKey = capString(String(key), FRONTMATTER_CAPS.maxKeyLength)
      budget.chars += safeKey.length
      out[safeKey] = normalizeValue(source[key], depth + 1, budget)
      count++
    }
    return out
  } finally {
    budget.ancestry.delete(obj)
  }
}

function capString(s: string, max: number): string {
  return s.length > max ? s.slice(0, max) + TRUNCATION_SUFFIX : s
}

/**
 * Render the Properties panel. `props` is rendered as the bounded, JSON-safe model
 * (re-normalized defensively so a direct caller can never overflow `renderValue`);
 * `raw` is the original frontmatter text (`FrontmatterSplit.raw`) shown verbatim in
 * raw mode (R15 — no `yaml.dump` round-trip, so the source stays faithful).
 */
export function renderProperties(
  props: Record<string, unknown> | null,
  mode: FrontmatterMode,
  raw = '',
): string {
  if (mode === 'hidden') return ''
  if (props == null) return ''

  const model = normalizeFrontmatter(props)
  if (Object.keys(model).length === 0) return ''

  if (mode === 'raw') {
    return renderRaw(raw)
  }
  return renderTable(model)
}

function renderRaw(raw: string): string {
  // Source-faithful: show the original frontmatter text, trimming only the trailing
  // line break the splitter captured after the closing `---` fence.
  const text = raw.replace(/\r?\n$/, '')
  if (text.length === 0) return ''
  return (
    `<div class="properties properties-raw">` +
    `<pre class="properties-code"><code class="language-yaml">${escapeHtml(text)}</code></pre>` +
    `</div>`
  )
}

function renderTable(props: Record<string, unknown>): string {
  return `<div class="properties"><table class="properties-table"><tbody>${renderRows(props)}</tbody></table></div>`
}

function renderRows(map: Record<string, unknown>): string {
  return Object.entries(map)
    .map(
      ([key, value]) =>
        `<tr class="property">` +
        `<th class="property-key">${escapeHtml(key)}</th>` +
        `<td class="property-value">${renderValue(value)}</td>` +
        `</tr>`,
    )
    .join('')
}

function renderValue(value: unknown): string {
  if (value == null) {
    return '<span class="property-empty"></span>'
  }
  if (Array.isArray(value)) {
    if (value.length === 0) {
      return '<span class="property-empty"></span>'
    }
    const chips = value
      .map((item) => {
        if (isPlainObject(item)) {
          return `<div class="property-chip property-chip-nested">${renderValue(item)}</div>`
        }
        return `<span class="property-chip">${escapeHtml(scalarToString(item))}</span>`
      })
      .join('')
    return `<div class="property-chips">${chips}</div>`
  }
  if (isPlainObject(value)) {
    return `<div class="property-nested"><table class="properties-table"><tbody>${renderRows(value)}</tbody></table></div>`
  }
  if (typeof value === 'boolean') {
    return `<span class="property-boolean">${value ? 'true' : 'false'}</span>`
  }
  if (typeof value === 'number') {
    return `<span class="property-number">${escapeHtml(String(value))}</span>`
  }
  return `<span class="property-text">${escapeHtml(String(value))}</span>`
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return value != null && typeof value === 'object' && !Array.isArray(value) && !(value instanceof Date)
}

function scalarToString(value: unknown): string {
  if (value == null) return ''
  if (value instanceof Date) return formatDate(value)
  return String(value)
}

/** Show a pure date as `YYYY-MM-DD`; otherwise the full ISO-8601 instant. */
function formatDate(d: Date): string {
  const iso = d.toISOString()
  return iso.endsWith('T00:00:00.000Z') ? iso.slice(0, 10) : iso
}

function escapeHtml(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;')
}
