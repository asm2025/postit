import { openingView, rememberView } from './openingView'

describe('calendar opening view', () => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })
  beforeEach(() => {
    localStorage.clear()
  })

  it('uses a view from the URL, wide or narrow', () => {
    expect(openingView('workweek', false)).toBe('workweek')
    expect(openingView('week', true)).toBe('week')
    expect(openingView('month', false)).toBe('month')
    expect(openingView('agenda', true)).toBe('agenda')
  })

  it('falls back to Month for an unknown or missing view on a wide page', () => {
    expect(openingView('nonsense', true)).toBe('month')
    expect(openingView(null, true)).toBe('month')
  })

  it('remembers the last view used on a wide page', () => {
    rememberView('week', true)
    expect(openingView(null, true)).toBe('week')
  })

  it('opens Agenda on a narrow page whatever was remembered', () => {
    rememberView('week', true)
    expect(openingView(null, false)).toBe('agenda')
  })

  it('does not remember a view chosen on a narrow page', () => {
    rememberView('week', true)
    rememberView('agenda', false)
    expect(openingView(null, true)).toBe('week')
  })

  it('tolerates blocked storage', () => {
    const getItem = vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new Error('blocked')
    })
    const setItem = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('blocked')
    })
    try {
      expect(openingView(null, true)).toBe('month')
      expect(() => {
        rememberView('week', true)
      }).not.toThrow()
    } finally {
      getItem.mockRestore()
      setItem.mockRestore()
    }
  })
})
