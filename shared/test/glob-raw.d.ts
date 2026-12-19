// Ambient typing for Vite/Vitest's `import.meta.glob`, used by the regex-feature
// guard test. The project sets `types: []`, so vite/client's ImportMeta
// augmentation isn't pulled in; this declares just the eager-`?raw` shape we use.
// It merges with vite/client's interface if that is ever added.
interface ImportMeta {
  glob(
    pattern: string | string[],
    options: { query: '?raw'; import: 'default'; eager: true },
  ): Record<string, string>
}
