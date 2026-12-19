/**
 * Post-build global smoke test (bundle globals R1, viewer-only preview.html R2).
 *
 * R1: with esbuild's `globalName` + a re-export entry, the IIFE bundle must expose the
 * renderer on its global (renderer → `mdpreviewRenderer.renderToHTML`; generator →
 * `mdpreview.renderToHTML` AND `mdpreview.extractAssetRefs`). We build each entry the same
 * way `esbuild.config.mjs` does (in-memory, `write:false`) and evaluate it to assert the
 * global is actually populated — catching the "globalName clobbers the manual global" bug.
 *
 * R2: `preview.html` must be viewer-only — it must NOT reference `renderer.bundle.js`
 * (the viewer injects it dynamically only on Path A), and must load `viewer.bundle.js`.
 *
 * Uses only esbuild (which ships its own types) + a Vite `?raw` import, so it needs no
 * `@types/node` (this repo's tsconfig sets `types: []`).
 */
import { build, type BuildOptions } from 'esbuild'
import { describe, it, expect } from 'vitest'
// Vite/vitest `?raw` import returns the file's text — no node:fs needed.
// Ambient type lives in test/build/raw.d.ts.
import previewHtml from '../../preview.html?raw'

const COMMON: BuildOptions = {
  bundle: true,
  format: 'iife',
  target: ['es2020', 'safari16'],
  write: false,
  logLevel: 'silent',
}

async function bundleEntry(entry: string, globalName: string, neutral = false): Promise<string> {
  const opts: BuildOptions = { ...COMMON, entryPoints: [entry], globalName }
  if (neutral) {
    opts.platform = 'neutral'
    opts.mainFields = ['module', 'main']
    opts.conditions = ['module', 'import', 'default']
  }
  const res = await build(opts)
  const out = res.outputFiles?.[0]?.text
  if (!out) throw new Error(`no output for ${entry}`)
  return out
}

/** Evaluates an IIFE bundle (`var <name> = (…)()`) and returns the populated global. */
function evalGlobal(code: string, name: string): Record<string, unknown> {
  // eslint-disable-next-line @typescript-eslint/no-implied-eval, no-new-func
  return new Function(`${code}\n;return ${name};`)() as Record<string, unknown>
}

describe('post-build global smoke (R1)', () => {
  it('renderer.bundle exposes renderToHTML on globalThis.mdpreviewRenderer', async () => {
    const code = await bundleEntry('src/bridge/renderer-entry.ts', 'mdpreviewRenderer')
    const g = evalGlobal(code, 'mdpreviewRenderer')
    expect(typeof g.renderToHTML).toBe('function')
  })

  it('generator.bundle exposes renderToHTML AND extractAssetRefs on globalThis.mdpreview', async () => {
    const code = await bundleEntry('src/bridge/generator-entry.ts', 'mdpreview', true)
    const g = evalGlobal(code, 'mdpreview')
    expect(typeof g.renderToHTML).toBe('function')
    expect(typeof g.extractAssetRefs).toBe('function')
  })
})

/** Strip HTML comments so a doc comment that merely names the bundle isn't a false match. */
function stripHtmlComments(html: string): string {
  return html.replace(/<!--[\s\S]*?-->/g, '')
}

describe('preview.html is viewer-only (R2)', () => {
  it('does NOT load renderer.bundle.js via a <script> tag', () => {
    const markup = stripHtmlComments(previewHtml)
    expect(markup).not.toMatch(/<script[^>]+src=["']renderer\.bundle\.js["']/)
    // belt-and-suspenders: no <script src="renderer…"> at all once comments are gone.
    expect(markup).not.toMatch(/renderer\.bundle\.js/)
  })

  it('loads viewer.bundle.js', () => {
    expect(previewHtml).toMatch(/<script[^>]+src=["']viewer\.bundle\.js["']/)
  })
})
