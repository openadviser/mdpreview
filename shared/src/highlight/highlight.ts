/**
 * Generation-time syntax highlighting (Agent-Math).
 *
 * `makeHighlighter()` returns the function passed to markdown-it's `highlight`
 * option. It runs highlight.js ONCE during the single render pass (in the
 * webview on Path A, in JSC on Path B) — there is no post-first-paint
 * re-highlighting. The output is the full, static `<pre><code class="hljs
 * language-x">…</code></pre>` block (§4.1/§4.5 of the implementation plan):
 * because the returned string starts with `<pre`, markdown-it uses it verbatim,
 * which lets us attach the `.hljs` class the theme stylesheets target.
 *
 * `makeInnerHighlighter()` returns the SAME highlighting but emits only the inner
 * highlighted HTML (no `<pre><code>` wrapper) — the source view (R19) supplies its
 * own single `<pre class="source-code">` wrapper and must not be double-wrapped.
 *
 * Hardening: a fixed language allow-list gates which grammars run, and there is
 * NO autodetection. An unknown / disallowed / missing language degrades to an
 * escaped plaintext block. A per-fence size cap (R18) bypasses highlight.js for
 * oversized code, degrading to escaped plaintext so a single huge fence cannot
 * pin the CPU. Pure (no DOM, no network).
 */
import hljs from 'highlight.js'

/**
 * Adversarial CPU cap (R18): code fences larger than this skip highlight.js and
 * fall back to escaped plaintext. Measured in UTF-16 code units, which bounds the
 * grammar's per-character work directly (and is a conservative proxy for bytes:
 * any string longer than this in units is also longer in UTF-8 bytes).
 */
const MAX_HIGHLIGHT_UNITS = 128_000

/**
 * Curated set of canonical highlight.js language ids we permit. Anything outside
 * this list falls back to escaped plaintext. Keep this conservative and common —
 * it bounds both grammar cost and surprise.
 */
const ALLOWED_LANGUAGES = new Set<string>([
  'bash',
  'c',
  'clojure',
  'cmake',
  'cpp',
  'csharp',
  'css',
  'dart',
  'diff',
  'dockerfile',
  'elixir',
  'erlang',
  'go',
  'gradle',
  'graphql',
  'groovy',
  'haskell',
  'http',
  'ini',
  'java',
  'javascript',
  'json',
  'julia',
  'kotlin',
  'less',
  'lua',
  'makefile',
  'markdown',
  'nginx',
  'objectivec',
  'perl',
  'php',
  'powershell',
  'python',
  'r',
  'ruby',
  'rust',
  'scala',
  'scss',
  'shell',
  'sql',
  'swift',
  'typescript',
  'vbnet',
  'xml',
  'yaml',
])

/**
 * Common short / alternate language tokens mapped to their canonical id above.
 * Languages that mean "no highlighting" (plain text) map to the empty string,
 * which forces the escaped-plaintext fallback.
 */
const LANGUAGE_ALIASES: Record<string, string> = {
  'c++': 'cpp',
  'c#': 'csharp',
  cs: 'csharp',
  docker: 'dockerfile',
  golang: 'go',
  h: 'cpp',
  hpp: 'cpp',
  htm: 'xml',
  html: 'xml',
  js: 'javascript',
  jsx: 'javascript',
  kt: 'kotlin',
  md: 'markdown',
  mdown: 'markdown',
  markdown: 'markdown',
  mjs: 'javascript',
  objc: 'objectivec',
  'obj-c': 'objectivec',
  plain: '',
  plaintext: '',
  ps: 'powershell',
  ps1: 'powershell',
  py: 'python',
  rb: 'ruby',
  rs: 'rust',
  sh: 'shell',
  shell: 'bash',
  text: '',
  toml: 'ini',
  ts: 'typescript',
  tsx: 'typescript',
  txt: '',
  yml: 'yaml',
  zsh: 'bash',
}

/** Minimal HTML-text escaper for the safe plaintext fallback path. */
function escapeHtml(input: string): string {
  return input
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}

/** Resolve a raw fence language token to a canonical, allow-listed id (or null). */
function resolveLanguage(lang: string): string | null {
  const key = lang.trim().toLowerCase()
  if (key.length === 0) return null
  const aliased = key in LANGUAGE_ALIASES ? LANGUAGE_ALIASES[key] : key
  if (aliased.length === 0) return null // explicit plaintext
  if (!ALLOWED_LANGUAGES.has(aliased)) return null
  // Defensive: only proceed if highlight.js actually has the grammar registered.
  return hljs.getLanguage(aliased) ? aliased : null
}

/**
 * Core highlighter: returns the inner highlighted HTML plus the canonical
 * language it was highlighted as (null ⇒ escaped plaintext fallback). Shared by
 * both the block (`makeHighlighter`) and inner (`makeInnerHighlighter`) variants.
 * Never throws.
 */
function highlightInner(code: string, lang: string): { html: string; language: string | null } {
  // R18: oversized fences bypass the grammar entirely → escaped plaintext.
  if (code.length > MAX_HIGHLIGHT_UNITS) {
    return { html: escapeHtml(code), language: null }
  }
  const language = resolveLanguage(lang)
  if (language === null) {
    return { html: escapeHtml(code), language: null }
  }
  try {
    const { value } = hljs.highlight(code, { language, ignoreIllegals: true })
    return { html: value, language }
  } catch {
    // A grammar should never throw with ignoreIllegals, but stay safe.
    return { html: escapeHtml(code), language: null }
  }
}

/**
 * Build the markdown-it `highlight` callback. The returned function takes the
 * raw code and a language token and returns a complete, static `<pre>` block.
 * It never throws.
 */
export function makeHighlighter(): (code: string, lang: string) => string {
  return (code: string, lang: string): string => {
    const { html, language } = highlightInner(code, lang)
    const cls = language ? `hljs language-${language}` : 'hljs'
    return `<pre><code class="${cls}">${html}</code></pre>`
  }
}

/**
 * Build an inner-only highlighter (R19) for the source view: returns just the
 * highlighted (or escaped-plaintext) inner HTML, with NO `<pre><code>` wrapper,
 * so the caller can place it inside its own single `<pre class="source-code">`
 * without producing nested `<pre>`. It never throws.
 */
export function makeInnerHighlighter(): (code: string, lang: string) => string {
  return (code: string, lang: string): string => highlightInner(code, lang).html
}
