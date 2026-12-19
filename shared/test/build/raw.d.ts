// Ambient declaration so `import html from '../../preview.html?raw'` typechecks under tsc.
// Vite/vitest's `?raw` loader returns the file's contents as a string at runtime.
declare module '*.html?raw' {
  const content: string
  export default content
}
