import { centerOffset, edgeStep, gridMinWidth } from './sideScroll'

describe('calendar side scroll', () => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })

  it('gives Month, Week and Work week a minimum width and leaves Agenda alone', () => {
    expect(gridMinWidth('month', 5)).toBe('49rem')
    expect(gridMinWidth('week', 5)).toBe('calc(4rem + 49rem)')
    expect(gridMinWidth('workweek', 5)).toBe('calc(4rem + 35rem)')
    expect(gridMinWidth('agenda', 5)).toBeUndefined()
  })

  it('gives the offset that centers a day in its frame', () => {
    const frame = new DOMRect(20, 0, 300, 400)
    expect(centerOffset(frame, new DOMRect(420, 0, 100, 50))).toBe(300)
  })

  it('steps only when the pointer is within 48 px of an edge, by at most 10 px a frame', () => {
    const frame = new DOMRect(20, 0, 300, 400)
    expect(edgeStep(170, frame)).toBe(0)
    expect(edgeStep(318, frame)).toBeGreaterThan(0)
    expect(edgeStep(22, frame)).toBeLessThan(0)
    expect(edgeStep(900, frame)).toBe(10)
  })
})
