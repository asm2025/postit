import type { CalendarItem, DayItem } from './queries'
import { hiddenPosts, periodDays, rangeOf, shiftAnchor, viewDays } from './range'

function entry(scheduledAt: string, jobId = 'j1'): DayItem {
  return {
    pending: false,
    item: {
      kind: 'job',
      job_id: jobId,
      post_id: 'p1',
      scheduled_at: scheduledAt,
      status: 'scheduled',
      campaign_id: null,
      campaign_color: null,
      text_head: 'Spring sale starts',
      account_ids: [],
      etag: '"v1"',
    } satisfies CalendarItem,
  }
}

describe('calendar ranges', () => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })

  const week = (firstDay: number, workDays: number[] = [1, 2, 3, 4, 5]) => ({ firstDay, workDays })

  it('month view returns the 42 days of the 6-week grid', () => {
    const days = viewDays('month', '2026-12-20', 0)
    expect(days).toHaveLength(42)
    expect(days[0]).toBe('2026-11-29')
    expect(days[41]).toBe('2027-01-09')
  })

  it('month grid starts on the locale week start', () => {
    const days = viewDays('month', '2026-12-20', 1)
    expect(days).toHaveLength(42)
    expect(days[0]).toBe('2026-11-30')
  })

  it('week view returns 7 days from the anchor', () => {
    const days = viewDays('week', '2026-12-20', 0)
    expect(days[0]).toBe('2026-12-20')
    expect(days[6]).toBe('2026-12-26')
    expect(days).toHaveLength(7)
  })

  it('spans the week of an anchor by its first day', () => {
    const sunday = viewDays('week', '2026-12-30', 0)
    expect([sunday[0], sunday[6]]).toEqual(['2026-12-27', '2027-01-02'])
    expect(viewDays('week', '2026-12-30', 6)[0]).toBe('2026-12-26')
    expect(periodDays('week', '2026-12-30', week(0))).toEqual({ first: '2026-12-27', last: '2027-01-02' })
  })

  it('workweek view keeps all seven days, so hidden posts are still loaded', () => {
    const days = viewDays('workweek', '2026-12-30', 0)
    expect(days).toHaveLength(7)
    expect(days[0]).toBe('2026-12-27')
    expect(days[6]).toBe('2027-01-02')
  })

  it('agenda view returns 30 days from the anchor', () => {
    const days = viewDays('agenda', '2026-12-20', 0)
    expect(days).toHaveLength(30)
    expect(days[0]).toBe('2026-12-20')
    expect(days[29]).toBe('2027-01-18')
  })

  it('rangeOf gives local midnight endpoints as UTC across a DST change', () => {
    expect(rangeOf(viewDays('week', '2026-03-08', 0), 'America/New_York')).toEqual({
      from: '2026-03-08T05:00:00.000Z',
      to: '2026-03-15T04:00:00.000Z',
    })
  })

  it('shifts the anchor by view', () => {
    expect(shiftAnchor('month', '2026-12-20', 1)).toBe('2027-01-01')
    expect(shiftAnchor('month', '2026-03-31', -1)).toBe('2026-02-01')
    expect(shiftAnchor('week', '2026-12-20', -1)).toBe('2026-12-13')
    expect(shiftAnchor('workweek', '2026-12-20', -1)).toBe('2026-12-13')
    expect(shiftAnchor('agenda', '2026-12-20', 1)).toBe('2027-01-19')
  })

  it('names the period shown by the toolbar', () => {
    expect(periodDays('month', '2026-12-20', week(0))).toEqual({ first: '2026-12-01', last: '2026-12-31' })
    expect(periodDays('agenda', '2026-12-20', week(0))).toEqual({ first: '2026-12-20', last: '2027-01-18' })
  })

  it('names the work week from its first to its last work day', () => {
    expect(periodDays('workweek', '2026-12-30', { firstDay: 0, workDays: [1, 2, 3, 4, 5] })).toEqual({
      first: '2026-12-28',
      last: '2027-01-01',
    })
    expect(periodDays('workweek', '2026-12-30', { firstDay: 6, workDays: [0, 5] })).toEqual({
      first: '2026-12-27',
      last: '2027-01-01',
    })
  })

  it('counts posts on hidden days of the week', () => {
    const days = viewDays('workweek', '2026-12-30', 0)
    const items = [
      entry('2026-12-27T10:00:00Z'), // Sunday
      entry('2026-12-29T10:00:00Z'), // Tuesday
      entry('2026-12-31T10:00:00Z'), // Thursday
      entry('2027-01-02T10:00:00Z'), // Saturday
      entry('2027-01-03T10:00:00Z'), // Sunday of the next week
      entry('2026-12-27T16:00:00Z'), // Monday 1:00 in Tokyo, though Sunday in UTC
    ]
    expect(hiddenPosts(items, days, { firstDay: 0, workDays: [1, 2, 3, 4, 5] }, 'Asia/Tokyo')).toBe(2)
    expect(hiddenPosts(items, days, { firstDay: 0, workDays: [1, 2, 3, 4, 5] }, 'UTC')).toBe(3)
  })
})
