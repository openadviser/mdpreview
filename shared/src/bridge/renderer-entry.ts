/**
 * Webview Path-A entry. Exposes the pure renderer on `globalThis.mdpreviewRenderer`
 * so `viewer.bundle.js` can call it without bundling the (heavy) markdown-it/KaTeX/
 * highlight stack into the always-loaded viewer.
 *
 * The global is populated by esbuild's `globalName: 'mdpreviewRenderer'` from the
 * re-export below — we deliberately do NOT hand-write `globalThis.mdpreviewRenderer = …`
 * because the IIFE `var mdpreviewRenderer = (…)()` esbuild emits would clobber it (R1).
 *
 * This bundle is NOT referenced by `preview.html`; the viewer injects it dynamically
 * only on Path A (when `req.preRendered == null`), so Path B never evaluates it (R2).
 */
/**
 * P0.6: `renderToHTML(req, opts?)` — the optional `{ source?: boolean }` second
 * arg (default true) is a JS-API-only surface: it rides the function signature,
 * never the RenderRequest (SCHEMA_VERSION stays 2; gen-contract.mjs enumerates
 * contract fields and would fail the build on any new one). The viewer passes
 * `{ source: false }` on apply-cycle renders while the source pane is hidden;
 * `sourceHtml` comes back as `''` (still a string — validators unchanged).
 */
export { renderToHTML } from '../core/pipeline'
export type { RenderOptions } from '../core/pipeline'
/**
 * Export surface (M2b): the pure HTML-export assembler rides on the renderer
 * bundle so Swift can invoke it in the webview (after any Path-A render the
 * global is guaranteed) via `callAsyncJavaScript` — the inlining/sanitizing
 * logic lives in ONE place (TS) and is never duplicated in Swift.
 */
export { assembleExportHTML, EXPORT_CSP } from '../export/assemble'
