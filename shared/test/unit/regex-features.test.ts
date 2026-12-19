/**
 * Regex-feature guard.
 *
 * Ventura-era Safari 16 / macOS-13 JavaScriptCore may fail to PARSE regex lookbehind
 * and named capture groups, and esbuild does NOT transpile them away — a single
 * occurrence makes the whole bundle fail to load. This test scans the shipped `src/`
 * tree and fails if any such construct is reintroduced.
 *
 * Note: lookbehind (`(? <=…)` / `(? <!…)`) and named groups (`(? <name>…)`) all begin
 * with the same 3-character sequence, so one substring check covers all three. The
 * needle is assembled at runtime so this guard file does not flag itself. Unicode
 * property escapes are intentionally allowed — they are supported on the target JSC.
 *
 * Source files are loaded via Vite/Vitest's `?raw` glob loader (the same mechanism
 * the corpus test uses) so the guard needs no Node `fs` types.
 */
import { describe, it, expect } from 'vitest'

const SRC: Record<string, string> = import.meta.glob('../../src/**/*.ts', {
  query: '?raw',
  import: 'default',
  eager: true,
})

// Assembled at runtime so the literal never appears in this file's own source.
const LOOKBEHIND_OR_NAMED = '(' + '?' + '<'

describe('src regex feature guard (Safari 16 / JSC)', () => {
  it('contains no lookbehind or named-group regex constructs', () => {
    const offenders: string[] = []
    for (const [path, text] of Object.entries(SRC)) {
      text.split('\n').forEach((line: string, i: number) => {
        if (line.includes(LOOKBEHIND_OR_NAMED)) {
          offenders.push(`${path}:${i + 1}: ${line.trim()}`)
        }
      })
    }
    expect(offenders).toEqual([])
  })

  it('actually scans a non-trivial number of source files', () => {
    expect(Object.keys(SRC).length).toBeGreaterThan(5)
  })
})
