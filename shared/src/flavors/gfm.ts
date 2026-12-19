/**
 * GitHub-Flavored-Markdown feature group.
 *
 * Enables the markdown-it built-ins (tables, strikethrough, linkify) and layers
 * the universally-expected extras on top: footnotes, task lists and definition
 * lists; when GFM is off, switches those built-ins off instead. Pure (no DOM) — runs identically in WKWebView and JavaScriptCore.
 */
import type { MarkdownIt } from 'markdown-it'

// These plugins ship no type declarations (no @types package exists) and resolve
// to plain untyped JS, so a `declare module` augmentation is rejected. Import
// them untyped instead; each is a standard markdown-it plugin function.
// @ts-expect-error no type declarations ship for this plugin
import footnote from 'markdown-it-footnote'
// @ts-expect-error no type declarations ship for this plugin
import taskLists from 'markdown-it-task-lists'
// @ts-expect-error no type declarations ship for this plugin
import deflist from 'markdown-it-deflist'

/**
 * The markdown-it built-in rules that belong to the GFM group. markdown-it's
 * `default` preset ships them ENABLED, so they must be switched off explicitly
 * when GFM is off ({@link disableGfm}); otherwise "GFM off" still renders them.
 */
const GFM_BUILTIN_RULES = ['table', 'strikethrough', 'linkify']

/**
 * Apply the GFM plugin set to a markdown-it instance.
 *
 * `table`, `strikethrough` and `linkify` are markdown-it built-in rules toggled
 * on via {@link MarkdownIt.enable}; footnotes/task-lists/deflist are plugins.
 */
export function applyGfm(md: MarkdownIt): void {
  // linkify-it now defaults to requiring a protocol. GFM also links www.example.org.
  md.linkify.set({ fuzzyLink: true })
  md.enable(GFM_BUILTIN_RULES)
  md.use(footnote).use(taskLists).use(deflist)
}

/**
 * Turn the GFM built-in rules off, leaving CommonMark semantics: tables,
 * strikethrough and bare-URL linkify render as plain text. `<https://…>`
 * autolinks are CommonMark and stay on. The GFM plugins are simply not added.
 */
export function disableGfm(md: MarkdownIt): void {
  md.disable(GFM_BUILTIN_RULES)
}
