// Vendors third-party static assets into the repo so the bundle is fully offline
// and CSP-friendly (font-src 'self', script-src 'self' — no CDN, no inline eval needs).
//
//   themes/katex.min.css        — KaTeX stylesheet (references fonts/ relatively)
//   themes/fonts/*.woff2        — KaTeX webfonts (so the relative url(fonts/...) resolves)
//   assets/mermaid.min.js       — Mermaid browser script, loaded by the host ONLY when a render
//                                 reports needsMermaid (kept out of the renderer bundle).
//
// Missing runtime assets are a release failure: the build must never silently
// ship without math fonts or diagram support.
import { mkdir, copyFile, readdir, access, rm } from 'node:fs/promises'
import { join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..')
const NM = join(ROOT, 'node_modules')

async function exists(p) {
  try {
    await access(p)
    return true
  } catch {
    return false
  }
}

let katexCount = 0
// --- KaTeX CSS + fonts -------------------------------------------------------
const katexCss = join(NM, 'katex/dist/katex.min.css')
const katexFontsDir = join(NM, 'katex/dist/fonts')
if (await exists(katexCss)) {
  await copyFile(katexCss, join(ROOT, 'themes/katex.min.css'))
  const fontsOut = join(ROOT, 'themes/fonts')
  await mkdir(fontsOut, { recursive: true })
  const fonts = (await readdir(katexFontsDir)).filter((f) => f.endsWith('.woff2'))
  for (const f of fonts) {
    await copyFile(join(katexFontsDir, f), join(fontsOut, f))
    katexCount++
  }
  console.log(`[vendor] KaTeX: katex.min.css + ${katexCount} woff2 fonts → themes/`)
} else {
  throw new Error('node_modules/katex/dist not found — run `npm ci` before building')
}

// --- Mermaid browser script --------------------------------------------------
const assetsOut = join(ROOT, 'assets')
await mkdir(assetsOut, { recursive: true })
const mermaidSrc = join(NM, 'mermaid/dist/mermaid.min.js')
const mermaidDst = join(assetsOut, 'mermaid.min.js')
const mermaidPlaceholder = join(assetsOut, 'mermaid.min.js.PLACEHOLDER')
if (!(await exists(mermaidSrc))) {
  throw new Error('node_modules/mermaid/dist/mermaid.min.js missing — run `npm ci` before building')
}
await copyFile(mermaidSrc, mermaidDst)
if (await exists(mermaidPlaceholder)) await rm(mermaidPlaceholder)
console.log('[vendor] Mermaid: dist/mermaid.min.js → assets/mermaid.min.js')

console.log(`[vendor] done (katex fonts: ${katexCount}, mermaid: vendored)`)
