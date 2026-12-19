/**
 * Post-build dist smoke test (bundle globals R1, viewer-only preview.html R2).
 *
 * Unlike test/build/smoke.test.ts (which rebuilds the entries in-memory), this
 * evaluates the ACTUAL emitted `dist/web/*.bundle.js` + `dist/web/preview.html`.
 * That makes it catch drift between `esbuild.config.mjs`'s `globalName` wiring and
 * the entry re-exports — proving the real runtime-loading artifacts expose the
 * renderer on their global (the R1 "globalName clobbers the manual global" bug),
 * and that the viewer bundle `preview.html` loads installs the `window.mdpreview`
 * bridge the native hosts call.
 *
 * Needs `npm run build` to have produced `dist/web/` first. When `dist/web/` is
 * absent (a fresh checkout, or CI's `npm test` step, which runs before the build)
 * the suite is skipped; set MDPREVIEW_REQUIRE_DIST=1 to turn a missing build into
 * a failure, e.g. in a post-build CI step.
 *
 * `import.meta.glob(... ?raw, eager)` reads each file's text at build time (ambient
 * shape in test/glob-raw.d.ts) — no node:fs, matching this repo's `types: []` tsconfig.
 */
import { describe, it, expect } from 'vitest'

const bundles = import.meta.glob('../../dist/web/*.bundle.js', {
  query: '?raw',
  import: 'default',
  eager: true,
})
const previews = import.meta.glob('../../dist/web/preview.html', {
  query: '?raw',
  import: 'default',
  eager: true,
})

const env = (globalThis as { process?: { env?: Record<string, string | undefined> } }).process
  ?.env
const requireDist = env?.MDPREVIEW_REQUIRE_DIST === '1'
const distMissing = Object.keys(bundles).length === 0 && Object.keys(previews).length === 0
const skipSuite = distMissing && !requireDist

function bundleSource(file: string): string {
  const hit = Object.entries(bundles).find(([k]) => k.endsWith(file))
  if (!hit) throw new Error(`dist/web/${file} not found — run \`npm run build\` first`)
  return hit[1]
}

function previewHtml(): string {
  const hit = Object.values(previews)[0]
  if (hit == null) throw new Error('dist/web/preview.html not found — run `npm run build` first')
  return hit
}

/**
 * esbuild emits the IIFE bundle as `var <name> = (() => {…})()`. Returning that
 * top-level binding proves the re-export actually populated the global — the R1
 * clobber would instead leave a `<name>` without `renderToHTML` on it.
 */
function evalGlobal(code: string, name: string): Record<string, unknown> {
  // eslint-disable-next-line @typescript-eslint/no-implied-eval, no-new-func
  return new Function(`${code}\n;return ${name};`)() as Record<string, unknown>
}

describe.skipIf(skipSuite)('shipping assets', () => {
  it('includes the offline renderer and notices, without the development harness', () => {
    const manifests = import.meta.glob('../../dist/web/manifest.json', {
      query: '?raw',
      import: 'default',
      eager: true,
    })
    const { assets } = JSON.parse(Object.values(manifests)[0])
    expect(Object.keys(assets)).toEqual(expect.arrayContaining([
      'assets/mermaid.min.js', 'themes/katex.min.css', 'themes/fonts/KaTeX_Main-Regular.woff2',
      'LICENSE.txt', 'NOTICE.txt', 'THIRD_PARTY_LICENSES.txt',
    ]))
    expect(Object.keys(assets)).not.toContain('__dev_harness.html')
  })
})

describe.skipIf(skipSuite)('post-build dist bundle smoke (R1)', () => {
  it('dist/web/renderer.bundle.js exposes renderToHTML on globalThis.mdpreviewRenderer', () => {
    const g = evalGlobal(bundleSource('renderer.bundle.js'), 'mdpreviewRenderer')
    expect(typeof g.renderToHTML).toBe('function')
  })

  it('dist/web/generator.bundle.js exposes renderToHTML AND extractAssetRefs on globalThis.mdpreview', () => {
    const g = evalGlobal(bundleSource('generator.bundle.js'), 'mdpreview')
    expect(typeof g.renderToHTML).toBe('function')
    expect(typeof g.extractAssetRefs).toBe('function')
  })
})

describe.skipIf(skipSuite)('post-build dist preview.html is viewer-only (R2)', () => {
  it('never loads renderer.bundle.js via a <script> (only mention is the R2 doc comment)', () => {
    // The literal filename appears once, inside the intentional R2 documentation
    // comment; strip comments so the assertion targets the real loading mechanism.
    const stripped = previewHtml().replace(/<!--[\s\S]*?-->/g, '')
    expect(stripped).not.toMatch(/renderer\.bundle\.js/)
  })

  it('loads viewer.bundle.js', () => {
    expect(previewHtml()).toMatch(/<script[^>]+src=["']viewer\.bundle\.js["']/)
  })
})

/**
 * The bridge methods the Swift hosts call on `window.mdpreview` (`MdPreviewApi` in
 * src/bridge/host-contract.ts).
 */
const VIEWER_API_METHODS = [
  'renderDocument',
  'setMode',
  'setAppearance',
  'applyTheme',
  'applyDocumentText',
  'beginBlockEdit',
  'prepareExportHTML',
  'settleEdits',
  'notifyEditOutcome',
]

/**
 * Evaluate the viewer bundle against a minimal `window`/`document` stand-in, so its
 * DOM-guarded `init()` runs, and return the `window.mdpreview` it installed together
 * with the IIFE's own `mdpreviewViewer` global.
 */
function evalViewer(code: string): { api: unknown; iifeGlobal: unknown } {
  const fakeWindow: Record<string, unknown> = {}
  const fakeDocument = { readyState: 'complete', addEventListener: (): void => {} }
  // eslint-disable-next-line @typescript-eslint/no-implied-eval, no-new-func
  return new Function(
    'window',
    'document',
    `${code}\n;return { api: window.mdpreview, iifeGlobal: mdpreviewViewer };`,
  )(fakeWindow, fakeDocument) as { api: unknown; iifeGlobal: unknown }
}

describe.skipIf(skipSuite)('post-build dist viewer bundle', () => {
  it('dist/web/viewer.bundle.js exists and is not empty', () => {
    expect(bundleSource('viewer.bundle.js').trim().length).toBeGreaterThan(0)
  })

  it('dist/web/viewer.bundle.js installs the window.mdpreview bridge', () => {
    const { api, iifeGlobal } = evalViewer(bundleSource('viewer.bundle.js'))
    expect(typeof iifeGlobal).toBe('object')
    expect(api).toBeTypeOf('object')
    const bridge = api as Record<string, unknown>
    for (const method of VIEWER_API_METHODS) {
      expect(typeof bridge[method], `window.mdpreview.${method}`).toBe('function')
    }
  })
})
