import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { installHostShim, isAllowedExternalUrl } from '../../src/bridge/host-shim'

/** Captures everything posted to the fake `webkit.messageHandlers.mdHost`. */
function fakeWebkit() {
  const posted: unknown[] = []
  ;(globalThis as { webkit?: unknown }).webkit = {
    messageHandlers: { mdHost: { postMessage: (m: unknown) => posted.push(m) } },
  }
  return posted
}

afterEach(() => {
  delete (globalThis as { webkit?: unknown }).webkit
  vi.restoreAllMocks()
})

describe('isAllowedExternalUrl', () => {
  it('allows http / https / mailto', () => {
    expect(isAllowedExternalUrl('https://example.com/path')).toBe(true)
    expect(isAllowedExternalUrl('http://example.com')).toBe(true)
    expect(isAllowedExternalUrl('mailto:nick@example.com')).toBe(true)
    expect(isAllowedExternalUrl('HTTPS://EXAMPLE.COM')).toBe(true)
  })

  it('rejects javascript:, file: and custom schemes', () => {
    expect(isAllowedExternalUrl('javascript:alert(1)')).toBe(false)
    expect(isAllowedExternalUrl('file:///etc/passwd')).toBe(false)
    expect(isAllowedExternalUrl('data:text/html,<h1>x</h1>')).toBe(false)
    expect(isAllowedExternalUrl('app-scheme://do-thing')).toBe(false)
  })

  it('rejects empty, relative, malformed and control-char URLs', () => {
    expect(isAllowedExternalUrl('')).toBe(false)
    expect(isAllowedExternalUrl('#')).toBe(false)
    expect(isAllowedExternalUrl('/relative/path')).toBe(false)
    expect(isAllowedExternalUrl('not a url')).toBe(false)
    expect(isAllowedExternalUrl('java\tscript:alert(1)')).toBe(false)
    expect(isAllowedExternalUrl('https://exa\nmple.com')).toBe(false)
    expect(isAllowedExternalUrl(undefined)).toBe(false)
    expect(isAllowedExternalUrl(42)).toBe(false)
  })
})

describe('installHostShim', () => {
  let posted: unknown[]
  beforeEach(() => {
    posted = fakeWebkit()
  })

  it('forwards notify* messages verbatim to mdHost', () => {
    const host = installHostShim()
    host.notifyReady({ type: 'ready', schemaVersion: 1 })
    host.notifyRendered({ type: 'rendered', height: 100, hasMermaid: false, durationMs: 12 })
    host.notifyError({ type: 'error', stage: 'render', message: 'boom' })
    expect(posted).toEqual([
      { type: 'ready', schemaVersion: 1 },
      { type: 'rendered', height: 100, hasMermaid: false, durationMs: 12 },
      { type: 'error', stage: 'render', message: 'boom' },
    ])
  })

  it('builds modeChanged and log messages', () => {
    const host = installHostShim()
    host.notifyModeChanged({ interaction: 'reading', surface: 'source' })
    host.log('warn', 'careful')
    expect(posted).toEqual([
      { type: 'modeChanged', view: { interaction: 'reading', surface: 'source' } },
      { type: 'log', level: 'warn', message: 'careful' },
    ])
  })

  it('forwards editApplied verbatim and builds the other edit messages', () => {
    const host = installHostShim()
    const edit = {
      type: 'editApplied' as const,
      editId: 'edit-1',
      renderToken: 'render-token-0001',
      documentRevision: 3,
      startLine: 4,
      endLine: 7,
      text: 'replacement\n',
    }
    host.notifyEditApplied(edit)
    host.notifyEditBlockStarted(4, 7)
    host.notifyEditBlockCancelled()
    host.requestOpenInApp()
    expect(posted).toEqual([
      edit,
      { type: 'editBlockStarted', start: 4, end: 7 },
      { type: 'editBlockCancelled' },
      { type: 'requestOpenInApp' },
    ])
  })

  it('openExternal posts openURL for allowed schemes', () => {
    const host = installHostShim()
    host.openExternal('https://example.com')
    expect(posted).toEqual([{ type: 'openURL', url: 'https://example.com' }])
  })

  it('openExternal blocks disallowed schemes and logs instead of opening', () => {
    const host = installHostShim()
    host.openExternal('javascript:alert(1)')
    expect(posted).toHaveLength(1)
    expect(posted[0]).toMatchObject({ type: 'log', level: 'warn' })
    expect(posted).not.toContainEqual(
      expect.objectContaining({ type: 'openURL' }),
    )
  })

  it('is a safe no-op when the webkit bridge is absent', () => {
    delete (globalThis as { webkit?: unknown }).webkit
    const host = installHostShim()
    expect(() => {
      host.notifyReady({ type: 'ready', schemaVersion: 2 })
      host.openExternal('https://example.com')
      host.notifyModeChanged({ interaction: 'reading', surface: 'rendered' })
      host.notifyEditBlockCancelled()
      host.requestOpenInApp()
      host.log('info', 'hi')
    }).not.toThrow()
  })

  it('swallows errors thrown by the host postMessage', () => {
    ;(globalThis as { webkit?: unknown }).webkit = {
      messageHandlers: {
        mdHost: {
          postMessage: () => {
            throw new Error('bridge exploded')
          },
        },
      },
    }
    const host = installHostShim()
    expect(() => host.notifyReady({ type: 'ready', schemaVersion: 1 })).not.toThrow()
  })
})
