/**
 * Curated theme registry. Each entry maps a stable `id` (the CSS file stem under
 * `themes/<id>.css`) to a human-facing `name` shown in the companion app's theme picker.
 * User custom CSS is layered on top of the selected theme by the viewer.
 */
export const THEMES: { id: string; name: string }[] = [
  { id: 'github', name: 'GitHub' },
  { id: 'typeset', name: 'Typeset' },
]

/** Default theme id when the user has not chosen one. */
export const DEFAULT_THEME = 'github'
