/**
 * JavaScriptCore Path-B entry (headless). Exposes the SAME pure renderer plus the
 * sibling-asset discovery helper on `globalThis.mdpreview` so the Swift `JSCPreRenderer`
 * can call `mdpreview.renderToHTML(req)` and `mdpreview.extractAssetRefs(markdown, profile)`
 * with no DOM/window present.
 *
 * IMPORTANT: this entry must NOT import any DOM/window/Mermaid code — it is bundled with
 * esbuild `platform: 'neutral'` and runs in a bare JSC context. The global is populated by
 * esbuild's `globalName: 'mdpreview'` from the re-exports below; we do NOT hand-write
 * `globalThis.mdpreview = …` because the emitted IIFE `var mdpreview = (…)()` would clobber
 * it (R1). This `globalThis.mdpreview` (renderer namespace) is distinct from the webview's
 * `window.mdpreview` (MdPreviewApi) — the two never share a runtime.
 */
export { renderToHTML, extractAssetRefs, renderRichTextHTML } from '../index'
/** Export surface (M2b): pure string assembly — safe in a bare JSC context. */
export { assembleExportHTML, EXPORT_CSP } from '../export/assemble'
