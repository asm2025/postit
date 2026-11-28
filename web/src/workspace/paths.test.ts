import { keepsOnSwitch } from './paths'

describe('keepsOnSwitch', () => {
  it('/ai stays on a workspace switch, and its detail pages do not', () => {
    expect(keepsOnSwitch('/ai')).toBe(true)
    expect(keepsOnSwitch('/ai/new')).toBe(false)
    expect(keepsOnSwitch('/ai/history')).toBe(false)
    expect(keepsOnSwitch('/ai/p-1')).toBe(false)
  })
})
