/**
 * Shared UTF-8 byte counting (plan §4).
 *
 * One canonical implementation imported by BOTH the pipeline and the source view
 * so the two can never drift. We do NOT use `TextEncoder`: bare JavaScriptCore
 * (Path B) does not guarantee it, and routing one path through `TextEncoder` and
 * the other through a hand-rolled loop would break the Path A / Path B byte-parity
 * guarantee. This loop is the single portable source of truth.
 *
 * Surrogate handling matches the WHATWG/Unicode encoder: a high surrogate counts
 * as a 4-byte code point ONLY when a valid low surrogate actually follows;
 * otherwise the unit is an unpaired surrogate and encodes as U+FFFD (3 bytes) and
 * we must NOT consume the next unit (the previous implementation skipped it even
 * when the low surrogate was invalid, under-counting and desyncing the index).
 *
 * Pure: no DOM, no window, no network.
 */
export function utf8ByteLength(s: string): number {
  let bytes = 0
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i)
    if (code < 0x80) {
      bytes += 1
    } else if (code < 0x800) {
      bytes += 2
    } else if (code >= 0xd800 && code <= 0xdbff) {
      // High surrogate. Only a *valid* trailing low surrogate forms a 4-byte
      // code point; otherwise this is an unpaired high surrogate (U+FFFD, 3 bytes)
      // and we leave the next unit for the loop to classify on its own.
      const next = i + 1 < s.length ? s.charCodeAt(i + 1) : 0
      if (next >= 0xdc00 && next <= 0xdfff) {
        bytes += 4
        i++ // consume the paired low surrogate
      } else {
        bytes += 3
      }
    } else {
      // Basic multilingual plane (3 bytes), including lone low surrogates
      // (0xDC00–0xDFFF), which also encode as U+FFFD (3 bytes).
      bytes += 3
    }
  }
  return bytes
}
