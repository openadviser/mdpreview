import { describe, it, expect } from 'vitest'
import { utf8ByteLength } from '../../src/core/bytes'

describe('utf8ByteLength', () => {
  it('counts ASCII as one byte each', () => {
    expect(utf8ByteLength('')).toBe(0)
    expect(utf8ByteLength('abc')).toBe(3)
  })

  it('counts 2- and 3-byte BMP code points', () => {
    expect(utf8ByteLength('é')).toBe(2) // U+00E9
    expect(utf8ByteLength('€')).toBe(3) // U+20AC
  })

  it('counts a valid surrogate pair as a single 4-byte code point', () => {
    expect(utf8ByteLength('😀')).toBe(4) // U+1F600
  })

  it('treats an unpaired HIGH surrogate as U+FFFD (3 bytes) without eating the next unit', () => {
    // High surrogate followed by ASCII: 3 (replacement) + 1 (ASCII) = 4.
    expect(utf8ByteLength('\uD83Dx')).toBe(4)
    // Lone high surrogate at end of string: 3.
    expect(utf8ByteLength('\uD83D')).toBe(3)
  })

  it('treats an unpaired LOW surrogate as U+FFFD (3 bytes)', () => {
    expect(utf8ByteLength('\uDE00')).toBe(3)
    // Reversed pair (low then high) is two unpaired surrogates: 3 + 3 = 6.
    expect(utf8ByteLength('\uDE00\uD83D')).toBe(6)
  })

  it('matches TextEncoder for mixed and malformed input', () => {
    const cases = ['abc', 'héllo €', '😀👍 mix', 'a\uD83Db', '\uDE00\uD83D', '']
    const enc = new TextEncoder()
    for (const s of cases) {
      expect(utf8ByteLength(s)).toBe(enc.encode(s).length)
    }
  })
})
