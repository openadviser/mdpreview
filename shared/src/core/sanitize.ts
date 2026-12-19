/**
 * HTML-escaping helper shared across the renderer core.
 *
 * Pure — no DOM, no window — so it runs identically in the WKWebView (Path A)
 * and in JavaScriptCore (Path B). Escapes the five characters that can break
 * out of HTML text/attribute context.
 */

const HTML_ESCAPES: Record<string, string> = {
  '&': '&amp;',
  '<': '&lt;',
  '>': '&gt;',
  '"': '&quot;',
  "'": '&#39;',
}

/** Escape `& < > " '` for safe insertion into HTML text or double-quoted attributes. */
export function escapeHtml(s: string): string {
  if (!/[&<>"']/.test(s)) return s
  return s.replace(/[&<>"']/g, (ch) => HTML_ESCAPES[ch] ?? ch)
}
