import { describe, it, expect } from 'vitest'
import { showOpenInAppButton } from '../../src/bridge/viewer-entry'
import type { HostCapabilities } from '../../src/bridge/host-contract'

function caps(over: Partial<HostCapabilities> = {}): HostCapabilities {
  return { editing: false, export: false, webToolbar: true, ...over }
}

describe('showOpenInAppButton — appex-only Open-in-MD-Preview affordance', () => {
  it('shows for the appex capability set (webToolbar, no editing)', () => {
    expect(showOpenInAppButton(caps())).toBe(true)
    expect(showOpenInAppButton({ editing: false, export: false, webToolbar: true })).toBe(true)
  })

  it('hides for the app document window (editing granted, native chrome)', () => {
    expect(showOpenInAppButton({ editing: true, export: true, webToolbar: false })).toBe(false)
  })

  it('hides when editing is granted even WITH a web toolbar', () => {
    expect(showOpenInAppButton(caps({ editing: true }))).toBe(false)
  })

  it('hides without the web toolbar (nowhere to put it)', () => {
    expect(showOpenInAppButton(caps({ webToolbar: false }))).toBe(false)
  })

  it('requires strict booleans, never truthiness (capabilities cross the untyped bridge)', () => {
    expect(showOpenInAppButton(caps({ webToolbar: 1 as never }))).toBe(false)
    expect(showOpenInAppButton(caps({ editing: 0 as never }))).toBe(false)
    expect(showOpenInAppButton(caps({ editing: undefined as never }))).toBe(false)
  })
})
