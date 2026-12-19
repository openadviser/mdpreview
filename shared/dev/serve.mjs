// Dev-only static server for eyeballing the renderer in a browser.
//   npm run dev   →   builds the bundle and serves the harness alongside it.
// Roots at shared/dist/web so the viewer's relative loads (renderer.bundle.js,
// assets/mermaid.min.js, themes/*.css) resolve exactly as they do inside the appex.
// No dependencies; not shipped.
import { createServer } from 'node:http'
import { readFile, access } from 'node:fs/promises'
import { join, extname, normalize } from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = join(fileURLToPath(new URL('.', import.meta.url)), '..', 'dist', 'web')
const PORT = Number(process.env.PORT || 4173)
const HARNESS_SRC = fileURLToPath(new URL('./harness.html', import.meta.url))

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.woff2': 'font/woff2',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.map': 'application/json; charset=utf-8',
}

try {
  await access(join(ROOT, 'viewer.bundle.js'))
} catch {
  console.error(`No build found at ${ROOT}. Run \`npm run build\` first (\`npm run dev\` does this for you).`)
  process.exit(1)
}

const server = createServer(async (req, res) => {
  // Strip query/hash, prevent path traversal, default to the harness.
  let urlPath = decodeURIComponent((req.url || '/').split('?')[0].split('#')[0])
  if (urlPath === '/' || urlPath === '') urlPath = '/__dev_harness.html'
  const rel = normalize(urlPath).replace(/^(\.\.[/\\])+/, '').replace(/^[/\\]+/, '')
  const filePath = join(ROOT, rel)
  if (!filePath.startsWith(ROOT)) {
    res.writeHead(403).end('forbidden')
    return
  }
  try {
    const body = await readFile(rel === '__dev_harness.html' ? HARNESS_SRC : filePath)
    res.writeHead(200, { 'content-type': TYPES[extname(filePath)] || 'application/octet-stream' })
    res.end(body)
  } catch {
    res.writeHead(404, { 'content-type': 'text/plain' }).end('not found')
  }
})

server.listen(PORT, () => {
  console.log(`\n  mdpreview dev harness → http://localhost:${PORT}/__dev_harness.html\n  (serving ${ROOT}; Ctrl-C to stop)\n`)
})
