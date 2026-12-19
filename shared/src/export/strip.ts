/**
 * Pure export-strip helpers — NO DOM, NO window, NO viewer state. Lives outside
 * viewer-entry so export modules (inline.ts) can compose it without pulling in the
 * viewer's self-initializing side effects; viewer-entry re-exports it for
 * compatibility with existing importers.
 */

/**
 * Strip renderer-emitted `data-source-*` attributes from serialized HTML. Pure and
 * regex-based ON RENDERER OUTPUT ONLY: the renderer emits these attributes itself
 * (double-quoted, no embedded quotes), so the pattern cannot over-match document
 * text — markdown content is HTML-escaped before it ever reaches an attribute
 * position. Exported for the Node unit tests.
 */
export function stripSourceAttributes(html: string): string {
  return html.replace(/\sdata-source-[a-z0-9-]+="[^"]*"/g, '')
}

/**
 * Chrome-ONLY half of the canonical stripper (plan P0.4/A1): everything the
 * editing viewer stamps into the pane that must NEVER survive into a serialized
 * export — toolbar, stray viewer buttons, block-edit textareas (live AND
 * committed-ghost), and the v1.2 editing-lifecycle attribute litter
 * (`tabindex="-1"` transient focus targets, `aria-busy` ghost state,
 * `data-entry` modality stamps, contenteditable artifacts) — WITHOUT touching
 * `data-source-*`. Split out so the viewer's export capture (A1: scrubbed
 * clone) can honor `includeSourceAttrs` while still always scrubbing chrome.
 * Safety argument (same as {@link stripSourceAttributes}): every stripped
 * construct is VIEWER-emitted (double-quoted attributes, no embedded quotes,
 * no nested same-tag containers), and document text is HTML-escaped by the
 * renderer, so the patterns cannot over-match content.
 */
export function stripEditingChrome(html: string): string {
  let out = html
  // Toolbar container — the REAL preview.html element is <header id="mdpreview-toolbar">
  // (O4); <div> is matched too for older captures. ensureToolbar emits only <button>
  // children, so the lazy match to the same closing tag cannot overrun.
  out = out.replace(/<(header|div)[^>]*\bid="mdpreview-toolbar"[^>]*>[\s\S]*?<\/\1>/g, '')
  // Stray viewer buttons outside the container (defensive).
  out = out.replace(
    /<button[^>]*\bclass="mdpreview-(?:toggle|open-in-app)"[^>]*>[\s\S]*?<\/button>/g,
    '',
  )
  // Block-edit textareas are REMOVED WHOLE, never just unstyled: an export
  // carrying raw markdown draft text would be silent content corruption. The
  // class TOKEN is matched anywhere in the attribute (not as the whole value)
  // because the committed ghost (A2) carries extra classes (`mdpreview-ghost`).
  out = out.replace(
    /<textarea[^>]*\bclass="[^"]*\bmdpreview-block-editor\b[^"]*"[^>]*>[\s\S]*?<\/textarea>/g,
    '',
  )
  // Attribute litter (P0.4). tabindex is stripped only at "-1" — that exact
  // value is the viewer's transient programmatic-focus stamp; any other value
  // would be renderer-foreign and is left for the forbidden-element passes.
  out = out.replace(/\stabindex="-1"/g, '')
  out = out.replace(/\saria-busy="[^"]*"/g, '')
  out = out.replace(/\sdata-entry="[^"]*"/g, '')
  return out.replace(/\scontenteditable="[^"]*"/g, '')
}

/**
 * Canonical export chrome stripper (plan P0.4): source attrs + editing chrome.
 * inline.ts delegates here (assemble.ts imports from THERE), so every export
 * path picks up the attribute stripping and the ghost-class textarea match.
 */
export function stripViewerChrome(html: string): string {
  return stripEditingChrome(stripSourceAttributes(html))
}
