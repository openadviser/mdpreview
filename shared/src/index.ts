/**
 * Public entry point for the mdpreview renderer core.
 *
 * Re-exports the one pure render function plus the bridge-contract types the
 * platform shells and bundle entries import.
 */
export { renderToHTML } from './core/pipeline'

/** Sibling-asset discovery for the JSC data-URI fallback path. */
export { extractAssetRefs } from './assets/refs'

/**
 * Pure DOCX/ODT export profile (v1.1) — no KaTeX, no scripts, no external refs.
 * Returns `{ html, warnings }` (v1.1 C2: per-image degradations are reported, not
 * silent). No Swift caller consumes the old string shape yet (M2b), so there is
 * deliberately NO compatibility wrapper.
 */
export { renderRichTextHTML } from './export/richtext'
export type { RichTextResult, RichTextOptions } from './export/richtext'

export { SCHEMA_VERSION } from './bridge/host-contract'

export type {
  RenderRequest,
  RenderResult,
  FlavorProfile,
  ThemeSpec,
  RenderSettings,
  ViewState,
  Interaction,
  Surface,
  HostCapabilities,
  Appearance,
  HostMessage,
  HostShim,
  MdPreviewApi,
  ExportHTMLOptions,
} from './bridge/host-contract'
