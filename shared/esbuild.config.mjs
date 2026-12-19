// Builds the three bundles of the mdpreview portable core into dist/web/:
//   viewer.bundle.js    — always loaded in the webview: bridge, mode toggle, theme apply, Mermaid injector
//   renderer.bundle.js  — markdown-it + KaTeX + highlight; NOT in preview.html — the viewer injects
//                         it dynamically in the webview ONLY on Path A (req.preRendered == null)
//   generator.bundle.js — same renderer, headless (no DOM) for the JavaScriptCore Path B fallback
//
// Deterministic, offline, no network. A manifest.json with per-asset sha256 + version
// is emitted so the host self-test can detect a stale/partial bundle copy.
import { build } from 'esbuild'
import { createHash } from 'node:crypto'
import { mkdir, readFile, writeFile, readdir, cp, rm } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { join } from 'node:path'

// The manifest and the extension include everything in this generated directory.
// Never carry retired assets or a previous dev harness into a release.
const OUTDIR = fileURLToPath(new URL('./dist/web', import.meta.url))
await rm(OUTDIR, { recursive: true, force: true })
await mkdir(OUTDIR, { recursive: true })

const common = {
  bundle: true,
  format: 'iife',
  target: ['es2020', 'safari16'],
  minify: true,
  sourcemap: true,
  legalComments: 'none',
  logLevel: 'info',
}

await Promise.all([
  build({ ...common, entryPoints: { 'viewer.bundle': 'src/bridge/viewer-entry.ts' }, outdir: OUTDIR, globalName: 'mdpreviewViewer' }),
  build({ ...common, entryPoints: { 'renderer.bundle': 'src/bridge/renderer-entry.ts' }, outdir: OUTDIR, globalName: 'mdpreviewRenderer' }),
  build({ ...common, entryPoints: { 'generator.bundle': 'src/bridge/generator-entry.ts' }, outdir: OUTDIR, platform: 'neutral', mainFields: ['module', 'main'], conditions: ['module', 'import', 'default'], globalName: 'mdpreview' }),
])

// Copy static assets that ship as files (preview.html, themes/, fonts/, vendored
// Mermaid, and the generated third-party license inventory).
// `assets/` keeps its subdir so the viewer's deterministic lazy-load of
// `assets/mermaid.min.js` (R3) resolves against preview.html's location.
for (const rel of ['preview.html', 'themes', 'assets', 'THIRD_PARTY_LICENSES.txt']) {
  await cp(rel, join(OUTDIR, rel), { recursive: true })
}

// Apache-2.0 requires redistributions to carry the project license and NOTICE.
// Keep them in the same embedded resource directory as the third-party notices
// so every DMG/app distribution contains the complete legal set.
for (const [source, destination] of [
  ['../LICENSE', 'LICENSE.txt'],
  ['../NOTICE', 'NOTICE.txt'],
]) {
  await cp(source, join(OUTDIR, destination))
}

// Emit manifest.json (version + per-asset sha256) for integrity self-test.
const pkg = JSON.parse(await readFile('package.json', 'utf8'))
async function walk(dir, base = dir) {
  const out = {}
  for (const e of await readdir(dir, { withFileTypes: true })) {
    const p = join(dir, e.name)
    if (e.isDirectory()) Object.assign(out, await walk(p, base))
    else if (!e.name.endsWith('.map') && e.name !== 'manifest.json') {
      out[p.slice(base.length + 1)] = createHash('sha256').update(await readFile(p)).digest('hex')
    }
  }
  return out
}
const manifest = {
  name: pkg.name,
  version: process.env.MDPREVIEW_VERSION ?? pkg.version,
  buildDate: process.env.SOURCE_DATE_EPOCH ? new Date(+process.env.SOURCE_DATE_EPOCH * 1000).toISOString() : null,
  gitSha: process.env.GIT_SHA ?? null,
  assets: await walk(OUTDIR),
}
await writeFile(join(OUTDIR, 'manifest.json'), JSON.stringify(manifest, null, 2))
console.log(`mdpreview core built → ${OUTDIR} (${Object.keys(manifest.assets).length} assets)`)
