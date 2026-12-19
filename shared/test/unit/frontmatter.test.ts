import { describe, it, expect } from 'vitest'
import {
  splitFrontmatter,
  renderProperties,
  normalizeFrontmatter,
  FRONTMATTER_CAPS,
} from '../../src/frontmatter/properties'

describe('splitFrontmatter', () => {
  it('parses a leading YAML block and strips it from the body', () => {
    const src = '---\ntitle: Hi\ntags: [a, b]\n---\n# Body\n'
    const r = splitFrontmatter(src)
    expect(r.properties).toEqual({ title: 'Hi', tags: ['a', 'b'] })
    expect(r.body).toBe('# Body\n')
    expect(r.raw).toBe('---\ntitle: Hi\ntags: [a, b]\n---\n')
  })

  it('returns null properties and an unchanged body when there is no frontmatter', () => {
    const src = '# Just a heading\n'
    const r = splitFrontmatter(src)
    expect(r.properties).toBeNull()
    expect(r.body).toBe(src)
    expect(r.raw).toBe('')
  })

  it('does NOT treat a bare `---` horizontal rule as frontmatter', () => {
    const src = '---\n\nSome text after a rule\n'
    const r = splitFrontmatter(src)
    expect(r.properties).toBeNull()
    expect(r.body).toBe(src)
  })

  it('leaves the body unchanged when the YAML is malformed', () => {
    const src = '---\nfoo: [unclosed\nbar: : :\n---\nbody\n'
    const r = splitFrontmatter(src)
    expect(r.properties).toBeNull()
    expect(r.body).toBe(src)
    expect(r.raw).toBe('')
  })

  it('handles empty frontmatter as an empty properties map', () => {
    const src = '---\n---\nbody\n'
    const r = splitFrontmatter(src)
    expect(r.properties).toEqual({})
    expect(r.body).toBe('body\n')
  })

  it('treats a comment-only block as empty and preserves the line offset', () => {
    const r = splitFrontmatter('---\n# editor note\n---\nbody\n')
    expect(r.properties).toEqual({})
    expect(r.body).toBe('body\n')
    expect(r.bodyStartLine).toBe(3)
  })

  it('leaves explicit timestamp tags outside the core schema untouched', () => {
    const src = '---\ndate: !!timestamp 2026-01-02\n---\nbody\n'
    const r = splitFrontmatter(src)
    expect(r.properties).toBeNull()
    expect(r.body).toBe(src)
  })

  it('is CRLF tolerant', () => {
    const src = '---\r\ntitle: Hi\r\n---\r\nbody\r\n'
    const r = splitFrontmatter(src)
    expect(r.properties).toEqual({ title: 'Hi' })
    expect(r.body).toBe('body\r\n')
  })

  it('does not treat a top-level scalar/array as a properties map', () => {
    const scalar = splitFrontmatter('---\njust a string\n---\nbody\n')
    expect(scalar.properties).toBeNull()
    expect(scalar.body).toBe('---\njust a string\n---\nbody\n')

    const arr = splitFrontmatter('---\n- a\n- b\n---\nbody\n')
    expect(arr.properties).toBeNull()
  })

  it('normalizes unquoted dates into JSON-safe ISO strings (safe schema, no Date objects)', () => {
    const r = splitFrontmatter('---\ndate: 2024-01-02\n---\nbody\n')
    // The core schema never emits live Date objects; the model is JSON-serializable.
    expect(r.properties?.date).toBe('2024-01-02')
    expect(() => JSON.stringify(r.properties)).not.toThrow()
  })

  it('returns a normalized, JSON-safe model as properties', () => {
    const r = splitFrontmatter('---\nnode: &n\n  child: *n\n---\nbody\n')
    // The recursive alias would be a cyclic graph; it must come back JSON-serializable.
    expect(() => JSON.stringify(r.properties)).not.toThrow()
  })
})

describe('normalizeFrontmatter (bounded, JSON-safe — R14)', () => {
  it('breaks recursive aliases with a circular placeholder', () => {
    const r = splitFrontmatter('---\nnode: &n\n  child: *n\n---\nbody\n')
    const node = r.properties?.node as Record<string, unknown>
    expect(node.child).toBe('[circular reference]')
    expect(() => JSON.stringify(r.properties)).not.toThrow()
  })

  it('keeps acyclic shared references (not flagged as circular)', () => {
    const shared = { a: 1 }
    const model = normalizeFrontmatter({ first: shared, second: shared })
    expect(model.first).toEqual({ a: 1 })
    expect(model.second).toEqual({ a: 1 })
  })

  it('caps nesting depth and replaces deeper values with a placeholder', () => {
    // Build a chain deeper than maxDepth.
    let leaf: Record<string, unknown> = { bottom: 'reached' }
    for (let i = 0; i < FRONTMATTER_CAPS.maxDepth + 4; i++) {
      leaf = { nested: leaf }
    }
    const model = normalizeFrontmatter(leaf)
    const flat = JSON.stringify(model)
    expect(flat).toContain('[max depth exceeded]')
    expect(flat).not.toContain('reached')
  })

  it('caps huge arrays to maxArrayLength', () => {
    const huge = Array.from({ length: 5000 }, (_, i) => i)
    const model = normalizeFrontmatter({ list: huge })
    expect((model.list as unknown[]).length).toBe(FRONTMATTER_CAPS.maxArrayLength)
  })

  it('caps huge maps to maxKeys', () => {
    const huge: Record<string, unknown> = {}
    for (let i = 0; i < 5000; i++) huge[`k${i}`] = i
    const model = normalizeFrontmatter(huge)
    expect(Object.keys(model).length).toBe(FRONTMATTER_CAPS.maxKeys)
  })

  it('truncates over-long scalar strings', () => {
    const long = 'x'.repeat(FRONTMATTER_CAPS.maxScalarLength + 50)
    const model = normalizeFrontmatter({ blob: long })
    const out = model.blob as string
    expect(out.length).toBe(FRONTMATTER_CAPS.maxScalarLength + 1) // + ellipsis
    expect(out.endsWith('…')).toBe(true)
  })

  it('truncates over-long keys', () => {
    const key = 'k'.repeat(FRONTMATTER_CAPS.maxKeyLength + 50)
    const model = normalizeFrontmatter({ [key]: 1 })
    const outKey = Object.keys(model)[0]
    expect(outKey.length).toBe(FRONTMATTER_CAPS.maxKeyLength + 1)
    expect(outKey.endsWith('…')).toBe(true)
  })

  it('coerces non-string scalars into JSON-safe values', () => {
    const r = splitFrontmatter('---\nnum: 3\nflag: false\nfloat: 1.5\nnix: ~\nnan: .nan\ninf: .inf\n---\nbody\n')
    expect(r.properties).toEqual({ num: 3, flag: false, float: 1.5, nix: null, nan: null, inf: null })
  })

  it('replaces exotic unsupported values with a placeholder', () => {
    const model = normalizeFrontmatter({ fn: () => 1, sym: Symbol('x') as unknown })
    expect(model.fn).toBe('[unsupported value]')
    expect(model.sym).toBe('[unsupported value]')
  })

  it('leaves the body untouched and yields null on malformed YAML', () => {
    const src = '---\nfoo: [unclosed\n\tbad: tab-indent\n---\nbody\n'
    const r = splitFrontmatter(src)
    expect(r.properties).toBeNull()
    expect(r.body).toBe(src)
  })
})

describe('normalizeFrontmatter — global budget + prototype-pollution guard (F3)', () => {
  it('bounds a shared-alias YAML DAG (no exponential fan-out)', () => {
    // billion-laughs: each anchor references the previous one many times, so a
    // naive expansion is exponential. The shared alias DAG must come back bounded.
    const WIDTH = 8
    const lines = ['a0: &a0 [1, 2, 3, 4]']
    for (let i = 1; i <= 8; i++) {
      lines.push(`a${i}: &a${i}`)
      for (let k = 0; k < WIDTH; k++) lines.push(`  - *a${i - 1}`)
    }
    const src = '---\n' + lines.join('\n') + '\n---\nbody\n'

    const start = Date.now()
    const r = splitFrontmatter(src)
    const json = JSON.stringify(r.properties)
    expect(Date.now() - start).toBeLessThan(1000)
    // Bounded output — nowhere near the 8^8 ≈ 16M-node naive expansion.
    expect(json.length).toBeLessThan(FRONTMATTER_CAPS.maxOutputChars * 4)
  })

  it('charges a global budget across a wide graph of repeated refs', () => {
    // One fat leaf referenced from far more keys than the char budget allows.
    const leaf: Record<string, unknown> = {}
    for (let i = 0; i < 50; i++) leaf[`k${i}`] = 'v'.repeat(100)
    const root: Record<string, unknown> = {}
    for (let i = 0; i < FRONTMATTER_CAPS.maxKeys; i++) root[`r${i}`] = leaf

    const model = normalizeFrontmatter(root)
    const json = JSON.stringify(model)
    // The CHAR budget (not maxKeys) is binding: fewer than maxKeys survive.
    expect(Object.keys(model).length).toBeLessThan(FRONTMATTER_CAPS.maxKeys)
    expect(json.length).toBeLessThan(FRONTMATTER_CAPS.maxOutputChars * 2)
  })

  it('rejects __proto__/constructor/prototype keys from parsed YAML (no pollution)', () => {
    const r = splitFrontmatter(
      '---\n__proto__:\n  polluted: true\nconstructor: nope\nprototype: nope\nsafe: ok\n---\nbody\n',
    )
    const props = r.properties as Record<string, unknown>
    expect(props.safe).toBe('ok')
    expect(Object.prototype.hasOwnProperty.call(props, '__proto__')).toBe(false)
    expect(Object.prototype.hasOwnProperty.call(props, 'constructor')).toBe(false)
    expect(Object.prototype.hasOwnProperty.call(props, 'prototype')).toBe(false)
    expect(({} as Record<string, unknown>).polluted).toBeUndefined()
  })

  it('strips dangerous keys + builds on a null prototype when normalizing directly', () => {
    const evil = {} as Record<string, unknown>
    // Define `__proto__` as a real own, enumerable key (how a hostile parser emits it).
    Object.defineProperty(evil, '__proto__', {
      value: { polluted: true },
      enumerable: true,
      configurable: true,
      writable: true,
    })
    evil.safe = 'ok'

    const model = normalizeFrontmatter(evil)
    expect(model.safe).toBe('ok')
    expect(Object.getPrototypeOf(model)).toBeNull()
    expect(Object.prototype.hasOwnProperty.call(model, '__proto__')).toBe(false)
    expect(({} as Record<string, unknown>).polluted).toBeUndefined()
  })
})

describe('renderProperties', () => {
  const props = {
    title: 'Hi',
    tags: ['a', 'b'],
    draft: true,
    count: 3,
  }

  it('returns empty string for hidden mode', () => {
    expect(renderProperties(props, 'hidden')).toBe('')
  })

  it('returns empty string for null properties', () => {
    expect(renderProperties(null, 'table')).toBe('')
  })

  it('returns empty string for an empty map', () => {
    expect(renderProperties({}, 'table')).toBe('')
  })

  it('renders a table with chips for arrays and typed booleans', () => {
    const html = renderProperties(props, 'table')
    expect(html).toContain('class="properties"')
    expect(html).toContain('<table class="properties-table">')
    expect(html).toContain('Hi')
    expect(html).toContain('class="property-chips"')
    expect(html).toContain('>a</span>')
    expect(html).toContain('>b</span>')
    expect(html).toContain('class="property-boolean">true</span>')
    expect(html).toContain('class="property-number">3</span>')
  })

  it('escapes HTML in keys and values', () => {
    const html = renderProperties({ '<k>': '<script>alert(1)</script>' }, 'table')
    expect(html).toContain('&lt;k&gt;')
    expect(html).toContain('&lt;script&gt;alert(1)&lt;/script&gt;')
    expect(html).not.toContain('<script>')
  })

  it('renders nested maps as an indented sub-table', () => {
    const html = renderProperties({ author: { name: 'Ada', org: 'OA' } }, 'table')
    expect(html).toContain('class="property-nested"')
    expect(html).toContain('Ada')
    expect(html).toContain('OA')
  })

  it('renders a normalized date as its ISO string (JSON-safe, no live Date object)', () => {
    const html = renderProperties({ date: new Date(Date.UTC(2024, 0, 2)) }, 'table')
    expect(html).toContain('class="property-text">2024-01-02</span>')
  })

  it('is bounded against a cyclic graph passed directly (no stack overflow)', () => {
    const cyclic: Record<string, unknown> = { name: 'root' }
    cyclic.self = cyclic
    const html = renderProperties(cyclic, 'table')
    expect(html).toContain('[circular reference]')
  })

  it('renders raw mode from the original frontmatter text, not a yaml.dump round-trip', () => {
    const raw = '---\ntitle: Hi\nweird:   spaced\n---\n'
    // Pass a different normalized model to prove raw mode ignores it and shows `raw` verbatim.
    const html = renderProperties({ title: 'Hi', tags: ['a'] }, 'raw', raw)
    expect(html).toContain('class="language-yaml"')
    expect(html).toContain('title: Hi')
    // Source-faithful: the original irregular spacing survives (a dump would re-flow it).
    expect(html).toContain('weird:   spaced')
    expect(html).not.toContain('tags')
  })

  it('renders nothing in raw mode when no raw text is available', () => {
    expect(renderProperties({ title: 'Hi' }, 'raw', '')).toBe('')
  })
})
