/**
 * Incremental block diff — PURE half of the no-flash commit patch (v1.2 plan
 * A1 part 1). No DOM, no window: inputs are arrays of top-level block outerHTML
 * STRINGS (previous vs next `result.html` split at the top level by the viewer
 * hub); output is an op list addressing live `previewEl.children` INDICES plus
 * the prevIndex→nextIndex map A3's queued click-through needs. The hub owns all
 * DOM application (template parse, keep-restamp, ghost-span exclusion,
 * post-patch invariant walk).
 *
 * Algorithm (locked): longest common PREFIX + longest common SUFFIX of
 * NORMALIZED blocks, with the overlap clamp
 * `suffix = min(lcsSuffix, min(prev.len, next.len) - prefix)` — without the
 * clamp, runs of identical blocks (hr,hr,hr) let prefix and suffix claim the
 * same element and the middle window goes negative. The middle window pairs up
 * to min length as `replace`; the remainder is `insert` or `remove`. An edit
 * commit changes exactly one contiguous source range, so a single window is
 * always sufficient (never a general LCS diff — O(n) and order-stable).
 */

/**
 * One patch op. Indices address the ORIGINAL arrays: `prevIndex` into
 * prevBlocks (== live `previewEl.children` position before any op applies),
 * `nextIndex` into nextBlocks (== the parsed next-`<template>` children).
 * `insert.atPrev` is the prev-array position the new block lands BEFORE (all
 * inserts in the single window share it: just before the kept suffix, i.e.
 * `prev.length - suffix`).
 */
export type PatchOp =
  | { kind: 'keep'; prevIndex: number; nextIndex: number }
  | { kind: 'replace'; prevIndex: number; nextIndex: number }
  | { kind: 'insert'; nextIndex: number; atPrev: number }
  | { kind: 'remove'; prevIndex: number }

export interface BlockDiff {
  /** Ops in document order: prefix keeps, replaces, inserts|removes, suffix keeps. */
  ops: PatchOp[]
  /**
   * Every SURVIVING prev block (kept or replaced) → its next index. A3 uses it
   * to relocate a queued top-level element after its block was replaced;
   * removed prev indices are absent (the queued open is dropped).
   */
  indexMap: Map<number, number>
}

/**
 * Comparison-only normalization: strip ALL `data-source-start`/`data-source-end`
 * attributes GLOBALLY in the string. GLOBALLY because P0.1 stamps them on
 * `list_item_open` at every depth — an anchored (leading-tag-only) strip would
 * see every nested list item as "changed" whenever line numbers shift and
 * defeat the whole diff. Values are matched loosely (`[^"]*`, not `\d+`) so a
 * malformed attr can never smuggle a real content difference past comparison
 * in one string but not the other. Never used for DOM application — `keep` ops
 * RE-STAMP the live attrs from the next template (A1 part 2).
 */
export function normalizeBlock(html: string): string {
  return html.replace(/\s*data-source-(?:start|end)="[^"]*"/g, '')
}

/**
 * Does this block's HTML contain a Mermaid placeholder? Matches the renderer's
 * emitted shape exactly (`markdownit.ts` fence override → `<pre class="mermaid">`,
 * later attr injection appends AFTER the class, so the `class="mermaid"`
 * substring survives). Escaped occurrences inside code blocks render as
 * `class=&quot;mermaid&quot;` and can never false-positive. A1 part 2 bumps the
 * mermaid `generation` only when a replaced/inserted/removed subtree matches —
 * kept blocks keep their rendered SVG untouched.
 */
export function containsMermaid(html: string): boolean {
  return html.includes('class="mermaid"')
}

/**
 * Diff two top-level block sequences into the minimal single-window op list.
 * Pure and total: any string arrays are accepted (empty included); ops replayed
 * over `prev` always reproduce `next` modulo {@link normalizeBlock} (fuzz-
 * asserted in the test suite).
 */
export function diffBlocks(prev: string[], next: string[]): BlockDiff {
  const prevNorm = prev.map(normalizeBlock)
  const nextNorm = next.map(normalizeBlock)
  const minLen = Math.min(prev.length, next.length)

  // Longest common prefix of normalized blocks.
  let prefix = 0
  while (prefix < minLen && prevNorm[prefix] === nextNorm[prefix]) prefix++

  // Longest common suffix, then the OVERLAP CLAMP: prefix and suffix must never
  // claim the same element (identical-run inputs like hr,hr,hr otherwise yield
  // prefix + suffix > minLen and a negative middle window).
  let lcsSuffix = 0
  while (
    lcsSuffix < minLen &&
    prevNorm[prev.length - 1 - lcsSuffix] === nextNorm[next.length - 1 - lcsSuffix]
  ) {
    lcsSuffix++
  }
  const suffix = Math.min(lcsSuffix, minLen - prefix)

  const prevMid = prev.length - suffix - prefix // ≥ 0 by the clamp
  const nextMid = next.length - suffix - prefix // ≥ 0 by the clamp
  const paired = Math.min(prevMid, nextMid)
  // All inserts land before the kept suffix (single contiguous window).
  const insertAt = prev.length - suffix

  const ops: PatchOp[] = []
  const indexMap = new Map<number, number>()

  // Document order keeps the DOM application a single forward walk.
  for (let i = 0; i < prefix; i++) {
    ops.push({ kind: 'keep', prevIndex: i, nextIndex: i })
    indexMap.set(i, i)
  }
  for (let k = 0; k < paired; k++) {
    ops.push({ kind: 'replace', prevIndex: prefix + k, nextIndex: prefix + k })
    indexMap.set(prefix + k, prefix + k)
  }
  for (let k = paired; k < nextMid; k++) {
    ops.push({ kind: 'insert', nextIndex: prefix + k, atPrev: insertAt })
  }
  for (let k = paired; k < prevMid; k++) {
    ops.push({ kind: 'remove', prevIndex: prefix + k })
  }
  for (let s = 0; s < suffix; s++) {
    const prevIndex = prev.length - suffix + s
    const nextIndex = next.length - suffix + s
    ops.push({ kind: 'keep', prevIndex, nextIndex })
    indexMap.set(prevIndex, nextIndex)
  }

  return { ops, indexMap }
}
