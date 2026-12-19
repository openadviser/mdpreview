/**
 * Mermaid injection — the ONLY DOM/webview-only piece of the renderer. The core emits
 * `<pre class="mermaid">…</pre>` placeholders; this runs the vendored Mermaid v11 UMD.
 * The viewer owns deterministic lazy-loading of `assets/mermaid.min.js` (injects the
 * <script> and awaits it) BEFORE calling this, so `globalThis.mermaid` is present by the
 * time we run (R3).
 *
 * Theme is resolved in Swift and passed in (Mermaid cannot follow prefers-color-scheme
 * and cannot re-theme an already-rendered SVG without a fresh run). Returns `true` only
 * when `mermaid.run` was actually invoked; `false` (a safe no-op) when the global
 * `mermaid` is absent or there are no diagrams to render. The caller flips its
 * `mermaidRendered` flag ONLY on `true`, so a missing global does not permanently mark
 * the document as rendered (R3).
 */

/** Minimal ambient surface of the vendored Mermaid v11 UMD that we actually call. */
interface MermaidRunOptions {
  querySelector?: string
  nodes?: ArrayLike<HTMLElement>
  suppressErrors?: boolean
}
interface MermaidApi {
  initialize(config: Record<string, unknown>): void
  run(options?: MermaidRunOptions): Promise<void>
}

declare global {
  // eslint-disable-next-line no-var
  var mermaid: MermaidApi | undefined
}

/**
 * Renders every `.mermaid` placeholder within `root` using the appearance-resolved
 * `theme`. Scoped to `root` (not the whole document) so re-theming a single preview
 * pane is possible.
 *
 * @returns `true` iff `mermaid.run` was actually invoked (the global was present and at
 *   least one `.mermaid` node existed); `false` for the no-op cases (Mermaid unavailable
 *   or no diagrams). Per-diagram failures are swallowed by `suppressErrors`, but the run
 *   still counts as having happened, so we still return `true`.
 */
export async function injectMermaid(root: ParentNode, theme: string): Promise<boolean> {
  const mermaid = globalThis.mermaid
  if (!mermaid) return false

  const nodes = Array.from(root.querySelectorAll<HTMLElement>('.mermaid'))
  if (nodes.length === 0) return false

  mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme })
  try {
    await mermaid.run({ nodes, suppressErrors: true })
  } catch {
    /* `suppressErrors` should swallow per-diagram failures; guard the run() call too. */
  }
  return true
}
