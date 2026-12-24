import { AGENDA_CHUNK, agendaChunks, firstDayOfWeek, periodDays, rangeOf, shiftAnchor, viewDays } from './range'

describe('calendar ranges', () => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })

  it('month view returns the 42 days of the 6-week grid', () => {
    const days = viewDays('month', '2026-12-20', 0, 30)
    expect(days).toHaveLength(42)
    expect(days[0]).toBe('2026-11-29')
    expect(days[41]).toBe('2027-01-09')
  })

  it('month grid starts on the locale week start', () => {
    const days = viewDays('month', '2026-12-20', 1, 30)
    expect(days).toHaveLength(42)
    expect(days[0]).toBe('2026-11-30')
  })

  it('week view returns 7 days from the anchor', () => {
    const days = viewDays('week', '2026-12-20', 0, 30)
    expect(days[0]).toBe('2026-12-20')
    expect(days[6]).toBe('2026-12-26')
    expect(days).toHaveLength(7)
  })

  it('rangeOf gives local midnight endpoints as UTC across a DST change', () => {
    expect(rangeOf(viewDays('week', '2026-03-08', 0, 30), 'America/New_York')).toEqual({
      from: '2026-03-08T05:00:00.000Z',
      to: '2026-03-15T04:00:00.000Z',
    })
  })

  it('reads the first day of the week from the locale', () => {
    expect(firstDayOfWeek('en-US')).toBe(0)
  })

  it('agenda chunks are consecutive 30-day spans under the 62-day cap', () => {
    const chunks = agendaChunks('2026-12-20', 3)
    expect(chunks).toHaveLength(3)
    for (const chunk of chunks) {
      expect(chunk).toHaveLength(AGENDA_CHUNK)
      const { from, to } = rangeOf(chunk, 'UTC')
      const days = (Date.parse(to) - Date.parse(from)) / (24 * 60 * 60 * 1000)
      expect(days).toBeLessThanOrEqual(62)
    }
    expect(chunks[1][0]).toBe('2027-01-19')
  })

  it('shifts the anchor by view', () => {
    expect(shiftAnchor('month', '2026-12-20', 1)).toBe('2027-01-01')
    expect(shiftAnchor('month', '2026-03-31', -1)).toBe('2026-02-01')
    expect(shiftAnchor('week', '2026-12-20', -1)).toBe('2026-12-13')
    expect(shiftAnchor('agenda', '2026-12-20', 1)).toBe('2027-01-19')
  })

  it('names the period shown by the toolbar', () => {
    expect(periodDays('month', '2026-12-20', 0, 1)).toEqual({ first: '2026-12-01', last: '2026-12-31' })
  })
})
