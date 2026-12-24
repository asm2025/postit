import { addDays, dateIn, isYmd, moveToDay, startOfDay, timeIn, weekdayOf } from './zone'

describe('zone math', () => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })

  it('reads the local date in a zone across UTC midnight', () => {
    expect(dateIn(Date.parse('2026-12-20T14:30:00Z'), 'Asia/Tokyo')).toBe('2026-12-20')
    expect(dateIn(Date.parse('2026-12-20T15:30:00Z'), 'Asia/Tokyo')).toBe('2026-12-21')
  })

  it('starts each day at local midnight, making a spring-forward day 23 hours long', () => {
    const before = startOfDay('2026-03-08', 'America/New_York')
    const after = startOfDay('2026-03-09', 'America/New_York')
    expect(before).toBe(Date.parse('2026-03-08T05:00:00Z'))
    expect(after).toBe(Date.parse('2026-03-09T04:00:00Z'))
    expect(after - before).toBe(23 * 60 * 60 * 1000)
  })

  it('returns the wall-clock time in a zone', () => {
    expect(timeIn(Date.parse('2026-12-20T14:30:00Z'), 'Asia/Tokyo')).toBe('23:30:00')
    expect(timeIn(Date.parse('2026-12-20T14:30:00Z'), 'UTC')).toBe('14:30:00')
  })

  it('moves an instant to a target day keeping its wall-clock time in the zone', () => {
    expect(moveToDay('2026-12-20T14:30:00Z', 'Asia/Tokyo', '2026-12-22')).toEqual({
      local: '2026-12-22T23:30:00',
      zone: 'Asia/Tokyo',
    })
  })

  it('adds days across month and year boundaries', () => {
    expect(addDays('2026-12-31', 1)).toBe('2027-01-01')
    expect(addDays('2027-01-01', -1)).toBe('2026-12-31')
    expect(addDays('2026-03-01', 1)).toBe('2026-03-02')
  })

  it('accepts only days that exist', () => {
    expect(isYmd('2028-02-29')).toBe(true)
    for (const raw of ['2026-02-29', '2026-13-01', '2026-99-99', '2026-00-10', '0000-01-01', '2026-1-1', '']) {
      expect(isYmd(raw), raw).toBe(false)
    }
  })

  it('returns the weekday with Sunday as 0', () => {
    expect(weekdayOf('2026-12-20')).toBe(0)
    expect(weekdayOf('2026-12-21')).toBe(1)
    expect(weekdayOf('2026-12-26')).toBe(6)
  })
})
