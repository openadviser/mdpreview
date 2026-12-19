// Ambient declaration so `import md from './corpus/x.md?raw'` typechecks under tsc.
// Vite/vitest's `?raw` loader returns the file's contents as a string at runtime.
declare module '*.md?raw' {
  const content: string
  export default content
}
// Same loader for stylesheet fixtures (the print.css belt-and-suspenders test).
declare module '*.css?raw' {
  const content: string
  export default content
}
