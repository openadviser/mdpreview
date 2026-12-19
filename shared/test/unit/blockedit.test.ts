import { describe, it, expect } from 'vitest'
import {
  SIZE_CAP_LIVE_PREVIEW,
  sliceBlock,
  makeEditId,
  canBeginEdit,
  editCommit,
  editCancel,
  isNoopCommit,
  livePreviewAvailable,
  blockEditRangeError,
  parseBlockRange,
  beginEditRefusal,
  beginEditRefusalForCycle,
  settleDecision,
  textareaRowCount,
  type ActiveBlockEdit,
} from '../../src/edit/blockedit'
import { IDLE_CYCLE, beginApply, beginCommit, refusalForCycle } from '../../src/edit/editcycle'
import { DEFAULT_MAX_BYTES } from '../../src/source/sourceview'
import type { HostCapabilities, ViewState } from '../../src/bridge/host-contract'

/** Charset/length rule locked for render tokens (F6) — edit ids reuse it. */
const TOKEN_RE = /^[a-z0-9-]{16,128}$/

function active(over: Partial<ActiveBlockEdit> = {}): ActiveBlockEdit {
  return { editId: 'edit-0123456789abcdef', startLine: 2, endLine: 4, originalText: 'a\nb', ...over }
}

function caps(over: Partial<HostCapabilities> = {}): HostCapabilities {
  return { editing: true, export: true, webToolbar: false, ...over }
}

function view(over: Partial<ViewState> = {}): ViewState {
  return { interaction: 'editing', surface: 'rendered', ...over }
}

describe('sliceBlock — 0-based, end-exclusive line extraction', () => {
  const doc = 'zero\none\ntwo\nthree\n'

  it('extracts a middle range without the final terminator (textarea seed form)', () => {
    expect(sliceBlock(doc, 1, 3)).toBe('one\ntwo')
  })

  it('extracts single lines at both document boundaries', () => {
    expect(sliceBlock(doc, 0, 1)).toBe('zero')
    expect(sliceBlock(doc, 3, 4)).toBe('three')
  })

  it('treats a last line without a trailing newline as a full line', () => {
    expect(sliceBlock('zero\none', 1, 2)).toBe('one')
    expect(sliceBlock('zero\none', 0, 2)).toBe('zero\none')
  })

  it('preserves CRLF line breaks INSIDE the block (source-faithful)', () => {
    expect(sliceBlock('a\r\nb\r\nc\r\n', 0, 2)).toBe('a\r\nb')
    // …and excludes the final line's CRLF terminator too.
    expect(sliceBlock('a\r\nb\r\n', 1, 2)).toBe('b')
  })

  it('keeps empty lines inside the range', () => {
    expect(sliceBlock('a\n\nb\n', 0, 3)).toBe('a\n\nb')
    expect(sliceBlock('a\n\nb\n', 1, 2)).toBe('')
  })

  it('is tolerant: clamps out-of-range bounds', () => {
    expect(sliceBlock(doc, 2, 99)).toBe('two\nthree')
    expect(sliceBlock(doc, -5, 1)).toBe('zero')
  })

  it('yields "" for empty/inverted ranges, empty docs, and non-integer bounds', () => {
    expect(sliceBlock(doc, 2, 2)).toBe('')
    expect(sliceBlock(doc, 3, 1)).toBe('')
    expect(sliceBlock('', 0, 1)).toBe('')
    expect(sliceBlock(doc, 0.5, 2)).toBe('')
    expect(sliceBlock(doc, 0, Number.NaN)).toBe('')
  })
})

describe('makeEditId — lowercase token in the locked render-token charset', () => {
  it('matches the locked charset/length rule', () => {
    for (let i = 0; i < 50; i++) {
      expect(makeEditId()).toMatch(TOKEN_RE)
    }
  })

  it('is unique across calls (idempotency key quality)', () => {
    const ids = new Set(Array.from({ length: 200 }, () => makeEditId()))
    expect(ids.size).toBe(200)
  })
})

describe('canBeginEdit — editing+rendered, capability, single edit', () => {
  it('allows only editing interaction ON the rendered surface with the capability and no open edit', () => {
    expect(canBeginEdit(view(), caps(), null)).toBe(true)
  })

  it('rejects the reading interaction and the source surface', () => {
    expect(canBeginEdit(view({ interaction: 'reading' }), caps(), null)).toBe(false)
    expect(canBeginEdit(view({ surface: 'source' }), caps(), null)).toBe(false)
  })

  it('rejects without the editing capability — strict boolean, never truthiness', () => {
    expect(canBeginEdit(view(), caps({ editing: false }), null)).toBe(false)
    expect(canBeginEdit(view(), { ...caps(), editing: 1 as never }, null)).toBe(false)
  })

  it('rejects while another edit is open (one at a time)', () => {
    expect(canBeginEdit(view(), caps(), active())).toBe(false)
  })
})

describe('editCommit / editCancel — transitions and the exact editApplied payload', () => {
  it('commit closes the edit and produces the exact payload', () => {
    const t = editCommit(active(), { renderToken: 'render-token-0001', documentRevision: 7 }, 'new text')
    expect(t.activeEdit).toBeNull()
    expect(t.message).toEqual({
      type: 'editApplied',
      editId: 'edit-0123456789abcdef',
      renderToken: 'render-token-0001',
      documentRevision: 7,
      startLine: 2,
      endLine: 4,
      text: 'new text',
    })
  })

  it('commit echoes the context keys verbatim (staleness/correlation are host concerns)', () => {
    const t = editCommit(active({ startLine: 0, endLine: 1 }), { renderToken: 't'.repeat(16), documentRevision: 0 }, '')
    expect(t.message?.documentRevision).toBe(0)
    expect(t.message?.renderToken).toBe('t'.repeat(16))
    expect(t.message?.text).toBe('')
  })

  it('cancel closes the edit and posts nothing', () => {
    expect(editCancel(active())).toEqual({ activeEdit: null, message: null })
    expect(editCancel(null)).toEqual({ activeEdit: null, message: null })
  })

  it('isNoopCommit flags unchanged text so M2a can route it through cancel', () => {
    expect(isNoopCommit(active({ originalText: 'same' }), 'same')).toBe(true)
    expect(isNoopCommit(active({ originalText: 'same' }), 'same ')).toBe(false)
    // CRLF vs LF is a REAL change — the buffer is source-faithful.
    expect(isNoopCommit(active({ originalText: 'a\r\nb' }), 'a\nb')).toBe(false)
  })
})

describe('livePreviewAvailable — rendered-surface editing size cap', () => {
  it('mirrors the sourceview oversize cap', () => {
    expect(SIZE_CAP_LIVE_PREVIEW).toBe(DEFAULT_MAX_BYTES)
  })

  it('is available up to and INCLUDING the cap, disabled above it', () => {
    expect(livePreviewAvailable(0)).toBe(true)
    expect(livePreviewAvailable(SIZE_CAP_LIVE_PREVIEW)).toBe(true)
    expect(livePreviewAvailable(SIZE_CAP_LIVE_PREVIEW + 1)).toBe(false)
  })

  it('fails safe (unavailable) on invalid byte lengths', () => {
    expect(livePreviewAvailable(-1)).toBe(false)
    expect(livePreviewAvailable(Number.NaN)).toBe(false)
    expect(livePreviewAvailable(Number.POSITIVE_INFINITY)).toBe(false)
  })
})

describe('blockEditRangeError — beginBlockEdit(start, end) argument constraint', () => {
  it('accepts well-formed [start, end) ranges', () => {
    expect(blockEditRangeError(0, 1)).toBeNull()
    expect(blockEditRangeError(12, 40)).toBeNull()
  })

  it('rejects non-integer / non-number bounds', () => {
    expect(blockEditRangeError(0.5, 2)).toBe('line range must be safe integers')
    expect(blockEditRangeError(0, Number.NaN)).toBe('line range must be safe integers')
    expect(blockEditRangeError('0' as never, 2)).toBe('line range must be safe integers')
    expect(blockEditRangeError(0, Number.MAX_SAFE_INTEGER + 1)).toBe(
      'line range must be safe integers',
    )
  })

  it('rejects negative starts and empty/inverted ranges', () => {
    expect(blockEditRangeError(-1, 2)).toBe('startLine must be >= 0')
    expect(blockEditRangeError(2, 2)).toBe('endLine must be greater than startLine')
    expect(blockEditRangeError(3, 1)).toBe('endLine must be greater than startLine')
  })
})

describe('parseBlockRange — data-source-* attribute parsing', () => {
  it('parses the exact form source-map.ts emits', () => {
    expect(parseBlockRange('0', '1')).toEqual({ start: 0, end: 1 })
    expect(parseBlockRange('12', '40')).toEqual({ start: 12, end: 40 })
  })

  it('rejects missing attributes', () => {
    expect(parseBlockRange(null, '2')).toBeNull()
    expect(parseBlockRange('1', undefined)).toBeNull()
  })

  it('rejects anything but plain non-negative decimals', () => {
    expect(parseBlockRange('', '2')).toBeNull()
    expect(parseBlockRange('+1', '2')).toBeNull()
    expect(parseBlockRange('-1', '2')).toBeNull()
    expect(parseBlockRange('1.5', '2')).toBeNull()
    expect(parseBlockRange('1e2', '200')).toBeNull()
    expect(parseBlockRange(' 1', '2')).toBeNull()
    expect(parseBlockRange('1', '9999999999')).toBeNull() // > 9 digits
  })

  it('rejects empty/inverted ranges', () => {
    expect(parseBlockRange('2', '2')).toBeNull()
    expect(parseBlockRange('3', '1')).toBeNull()
  })
})

describe('beginEditRefusal — reason-carrying begin gate', () => {
  it('allows exactly when canBeginEdit AND livePreviewAvailable allow', () => {
    const views = [view(), view({ interaction: 'reading' }), view({ surface: 'source' })]
    const capsList = [caps(), caps({ editing: false })]
    const actives = [null, active()]
    const sizes = [0, SIZE_CAP_LIVE_PREVIEW, SIZE_CAP_LIVE_PREVIEW + 1]
    for (const v of views) {
      for (const c of capsList) {
        for (const a of actives) {
          for (const s of sizes) {
            expect(beginEditRefusal(v, c, a, s) === null).toBe(
              canBeginEdit(v, c, a) && livePreviewAvailable(s),
            )
          }
        }
      }
    }
  })

  it('names each refusal cause', () => {
    expect(beginEditRefusal(view(), caps(), active(), 0)).toBe('a block edit is already open')
    expect(beginEditRefusal(view({ interaction: 'reading' }), caps(), null, 0)).toBe(
      'block editing requires the editing interaction on the rendered surface',
    )
    expect(beginEditRefusal(view({ surface: 'source' }), caps(), null, 0)).toBe(
      'block editing requires the editing interaction on the rendered surface',
    )
    expect(beginEditRefusal(view(), caps({ editing: false }), null, 0)).toBe(
      'editing capability not granted',
    )
    expect(beginEditRefusal(view(), caps(), null, SIZE_CAP_LIVE_PREVIEW + 1)).toBe(
      'document exceeds the live-preview size cap',
    )
  })

  it('returns null on the happy path', () => {
    expect(beginEditRefusal(view(), caps(), null, 42)).toBeNull()
  })

  it("refuses with 'documentApplyPending' while a document apply is in flight (C3#5)", () => {
    // The latch is a global gate: an applyDocumentText re-render is about to
    // replace the pane DOM wholesale, so no new edit may open against it.
    expect(beginEditRefusal(view(), caps(), null, 0, true)).toBe('documentApplyPending')
    // It outranks every other refusal — the latch names itself even when other
    // gates would also refuse.
    expect(beginEditRefusal(view({ interaction: 'reading' }), caps(), null, 0, true)).toBe(
      'documentApplyPending',
    )
    expect(beginEditRefusal(view(), caps(), active(), 0, true)).toBe('documentApplyPending')
  })

  it('the pending-apply latch defaults to false (existing callers unchanged)', () => {
    expect(beginEditRefusal(view(), caps(), null, 42, false)).toBeNull()
    expect(beginEditRefusal(view(), caps(), null, 42)).toBeNull()
  })
})

describe('beginEditRefusalForCycle — EditCycle-aware begin gate (P0.2)', () => {
  const committing = beginCommit(IDLE_CYCLE, 'edit-0123456789abcdef', 7).next
  const applying = beginApply(committing, 'edit-0123456789abcdef', 8).next

  it('reduces to beginEditRefusal when the cycle is idle (no latch argument — the cycle IS the latch)', () => {
    expect(beginEditRefusalForCycle(view(), caps(), null, 42, IDLE_CYCLE)).toBeNull()
    expect(beginEditRefusalForCycle(view(), caps(), active(), 0, IDLE_CYCLE)).toBe(
      'a block edit is already open',
    )
    expect(beginEditRefusalForCycle(view({ surface: 'source' }), caps(), null, 0, IDLE_CYCLE)).toBe(
      'block editing requires the editing interaction on the rendered surface',
    )
    expect(
      beginEditRefusalForCycle(view(), caps(), null, SIZE_CAP_LIVE_PREVIEW + 1, IDLE_CYCLE),
    ).toBe('document exceeds the live-preview size cap')
  })

  it('refuses while COMMITTING — the Bug #1 gap the old apply-pending latch missed', () => {
    // Before the host push arrives, documentApplyPending was still false; the
    // cycle covers the window from the moment the commit is minted.
    expect(beginEditRefusalForCycle(view(), caps(), null, 0, committing)).toContain('committing')
  })

  it('refuses while APPLYING, naming the phase', () => {
    expect(beginEditRefusalForCycle(view(), caps(), null, 0, applying)).toContain('applying')
  })

  it('the cycle gate outranks every per-edit refusal (mirrors the old latch ordering)', () => {
    expect(beginEditRefusalForCycle(view({ interaction: 'reading' }), caps(), null, 0, committing)).toBe(
      refusalForCycle(committing),
    )
    expect(beginEditRefusalForCycle(view(), caps(), active(), 0, applying)).toBe(
      refusalForCycle(applying),
    )
  })
})

describe('settleDecision — commit-if-dirty-else-cancel (locked settle semantics)', () => {
  it('does nothing when no edit is open', () => {
    expect(settleDecision(null, 'anything')).toBe('none')
  })

  it('cancels a clean (noop) edit — never dirties the document', () => {
    expect(settleDecision(active({ originalText: 'same' }), 'same')).toBe('cancel')
  })

  it('commits a dirty edit — an open edit never crosses a re-render boundary', () => {
    expect(settleDecision(active({ originalText: 'a' }), 'b')).toBe('commit')
    // Whitespace and CRLF differences are REAL changes (source-faithful buffer).
    expect(settleDecision(active({ originalText: 'a' }), 'a ')).toBe('commit')
    expect(settleDecision(active({ originalText: 'a\r\nb' }), 'a\nb')).toBe('commit')
  })
})

describe('textareaRowCount — initial swap-textarea sizing', () => {
  it('counts one row per seeded line', () => {
    expect(textareaRowCount('')).toBe(1)
    expect(textareaRowCount('one line')).toBe(1)
    expect(textareaRowCount('a\nb')).toBe(2)
    expect(textareaRowCount('a\r\nb\r\nc')).toBe(3)
  })

  it('counts a trailing newline as an extra (empty) row', () => {
    expect(textareaRowCount('a\n')).toBe(2)
  })
})
