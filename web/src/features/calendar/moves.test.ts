import { startOfDay } from '@/lib/zone'
import { dragTarget, isPast, openingScroll, slotTime } from './moves'

describe('calendar moves', () => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })

  // Asia/Tokyo is UTC+9; 2026-12-20T00:07:33Z is 09:07:33 there.
  it('drags by wall-clock distance in the zone', () => {
    expect(dragTarget('2026-12-20T00:07:33Z', 'Asia/Tokyo', { days: 0, milliseconds: 900_000 }).local).toBe(
      '2026-12-20T09:22:33',
    )
    expect(dragTarget('2026-12-20T00:07:33Z', 'Asia/Tokyo', { days: 2, milliseconds: 0 }).local).toBe(
      '2026-12-22T09:07:33',
    )
    expect(dragTarget('2026-12-20T14:50:00Z', 'Asia/Tokyo', { days: 0, milliseconds: 900_000 }).local).toBe(
      '2026-12-21T00:05:00',
    )
    expect(dragTarget('2026-12-20T00:07:33Z', 'Asia/Tokyo', { days: 0, milliseconds: 900_000 }).zone).toBe('Asia/Tokyo')
  })

  it('moves in 15-minute steps from the post own time, also when the distance starts off the slot grid', () => {
    // Dragged out of "+N more", the distance is measured from the earliest hidden post (10:07), not from a slot.
    const at = '2026-12-20T01:10:00Z' // 10:10 in Tokyo
    const minutes = (n: number) => n * 60_000
    expect(dragTarget(at, 'Asia/Tokyo', { days: 0, milliseconds: minutes(233) }).local).toBe('2026-12-20T14:10:00')
    expect(dragTarget(at, 'Asia/Tokyo', { days: 0, milliseconds: minutes(-127) }).local).toBe('2026-12-20T08:10:00')
    expect(dragTarget(at, 'Asia/Tokyo', { days: 1, milliseconds: minutes(-7) }).local).toBe('2026-12-21T10:10:00')
  })

  it('keeps a wall time that a clock change skips, for the server to refuse', () => {
    // New York skips 02:00–03:00 on 2027-03-14: the skipped time is kept, for the server to refuse.
    expect(dragTarget('2027-03-13T07:30:00Z', 'America/New_York', { days: 1, milliseconds: 0 }).local).toBe(
      '2027-03-14T02:30:00',
    )
  })

  it('calls a time at or before now past', () => {
    const now = Date.parse('2026-12-20T03:10:00Z') // 12:10 in Tokyo
    expect(isPast({ local: '2026-12-20T12:10:00', zone: 'Asia/Tokyo' }, now)).toBe(true)
    expect(isPast({ local: '2026-12-20T12:11:00', zone: 'Asia/Tokyo' }, now)).toBe(false)
  })

  it('calls an ambiguous fall-back time past only when all its occurrences are', () => {
    // New York repeats 01:30 on 2026-11-01: the first is 05:30Z (EDT), the second 06:30Z (EST).
    const at = { local: '2026-11-01T01:30:00', zone: 'America/New_York' }
    expect(isPast(at, Date.parse('2026-11-01T05:29:00Z'))).toBe(false)
    expect(isPast(at, Date.parse('2026-11-01T05:30:00Z'))).toBe(false)
    expect(isPast(at, Date.parse('2026-11-01T06:00:00Z'))).toBe(false)
    expect(isPast(at, Date.parse('2026-11-01T06:30:00Z'))).toBe(true)
  })

  it('rounds the next Month quarter hour on the local wall clock', () => {
    const day = (ymd: string) => startOfDay(ymd, 'Asia/Tokyo')
    expect(slotTime(day('2026-12-20'), 'Asia/Tokyo', 'month', Date.parse('2026-12-20T03:15:00Z'))).toBe(
      '2026-12-20T12:30',
    )
    expect(slotTime(day('2026-12-20'), 'Asia/Tokyo', 'month', Date.parse('2026-12-20T14:45:00Z'))).toBeNull()
  })

  it('gives the time an empty slot starts a post at', () => {
    const now = Date.parse('2026-12-20T03:10:00Z') // 12:10 in Tokyo
    const day = (ymd: string) => startOfDay(ymd, 'Asia/Tokyo')
    expect(slotTime(day('2026-12-21'), 'Asia/Tokyo', 'month', now)).toBe('2026-12-21T09:00')
    expect(slotTime(day('2026-12-20'), 'Asia/Tokyo', 'month', now)).toBe('2026-12-20T12:15')
    expect(slotTime(day('2026-12-19'), 'Asia/Tokyo', 'month', now)).toBeNull()
    expect(slotTime(day('2026-12-20'), 'Asia/Tokyo', 'month', Date.parse('2026-12-20T14:50:00Z'))).toBeNull() // 23:50
    expect(slotTime(Date.parse('2026-12-20T03:15:00Z'), 'Asia/Tokyo', 'week', now)).toBe('2026-12-20T12:15')
    expect(slotTime(Date.parse('2026-12-20T03:00:00Z'), 'Asia/Tokyo', 'week', now)).toBeNull()
  })

  it('starts today in Month at 9:00 before it has passed, and at the next quarter after it', () => {
    const day = (ymd: string) => startOfDay(ymd, 'Asia/Tokyo')
    const beforeNine = Date.parse('2026-12-19T23:50:00Z') // 08:50 on Dec 20 in Tokyo
    expect(slotTime(day('2026-12-20'), 'Asia/Tokyo', 'month', beforeNine)).toBe('2026-12-20T09:00')
    const atNine = Date.parse('2026-12-20T00:00:00Z') // 09:00 exactly
    expect(slotTime(day('2026-12-20'), 'Asia/Tokyo', 'month', atNine)).toBe('2026-12-20T09:15')
  })

  it('treats Work week slots like Week slots and Agenda as having none', () => {
    const now = Date.parse('2026-12-20T03:10:00Z')
    expect(slotTime(Date.parse('2026-12-20T03:15:00Z'), 'Asia/Tokyo', 'workweek', now)).toBe('2026-12-20T12:15')
    expect(slotTime(Date.parse('2026-12-20T03:00:00Z'), 'Asia/Tokyo', 'workweek', now)).toBeNull()
    expect(slotTime(startOfDay('2026-12-21', 'Asia/Tokyo'), 'Asia/Tokyo', 'agenda', now)).toBeNull()
  })

  it('opens Week views an hour above now, never before midnight', () => {
    const now = Date.parse('2026-12-20T03:10:00Z')
    expect(openingScroll(now, 'Asia/Tokyo')).toBe('11:10:00')
    expect(openingScroll(Date.parse('2026-12-20T15:20:00Z'), 'Asia/Tokyo')).toBe('00:00:00') // 00:20
  })
})
