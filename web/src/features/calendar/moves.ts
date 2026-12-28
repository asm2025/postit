import { scheduleInstant } from '@/components/kit/ScheduleInput'
import { dateIn, timeIn, zoneOffsetMs } from '@/lib/zone'
import type { CalendarView } from './range'

export interface WallTime {
  local: string
  zone: string
}

const WALL_DAY = 24 * 60 * 60 * 1000
const HOUR = 3_600_000
const STEP = 15 * 60 * 1000

/**
 * Moves a post's wall-clock time by a drag distance, keeping a time a clock change skips for the server to refuse.
 * The distance is rounded up to whole 15-minute steps: a post dragged out of "+N more" is measured from the earliest
 * hidden post's own time, which is past the start of its slot, so the distance comes out short.
 */
export function dragTarget(scheduledAt: string, zone: string, delta: { days: number; milliseconds: number }): WallTime {
  const at = Date.parse(scheduledAt)
  const [y, m, d] = dateIn(at, zone).split('-').map(Number)
  const [h, min, s] = timeIn(at, zone).split(':').map(Number)
  const wall = Date.UTC(y, m - 1, d, h, min, s) + delta.days * WALL_DAY + Math.ceil(delta.milliseconds / STEP) * STEP
  const iso = new Date(wall).toISOString()
  return { local: `${iso.slice(0, 10)}T${iso.slice(11, 19)}`, zone }
}

/** Every instant a wall-clock time stands for in its zone; empty when the time does not exist. */
function wallInstants(at: WallTime): number[] {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(at.local)
  if (!m) return []
  const [year, month, day, hour, minute] = [Number(m[1]), Number(m[2]), Number(m[3]), Number(m[4]), Number(m[5])]
  const sec = m.at(6)
  const asUtc = Date.UTC(year, month - 1, day, hour, minute, Number(sec ?? 0))
  const local = `${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${sec ?? '00'}`
  // Offsets in force around the wall time (its own day and a day either side) cover both sides of a clock change.
  const offsets = new Set<number>()
  for (const shift of [-24, -18, -12, -6, 0, 6, 12, 18, 24]) {
    offsets.add(zoneOffsetMs(at.zone, asUtc + shift * HOUR))
  }
  const found = new Set<number>()
  for (const offset of offsets) {
    const candidate = asUtc - offset
    if (`${dateIn(candidate, at.zone)}T${timeIn(candidate, at.zone)}` === local) found.add(candidate)
  }
  return [...found].sort((a, b) => a - b)
}

/** Whether a wall time is at or before `nowMs`; an ambiguous one is past only when all its instants are. */
export function isPast(at: WallTime, nowMs: number): boolean {
  const instants = wallInstants(at)
  if (instants.length === 0) {
    const ms = scheduleInstant(at)
    return ms === null || ms <= nowMs
  }
  return instants.every((ms) => ms <= nowMs)
}

/**
 * The wall time (`YYYY-MM-DDTHH:MM`) a clicked slot starts a post at, or null when it starts none.
 * Month cells use 9:00, or the next quarter hour once 9:00 has passed today; Week views use their slot.
 */
export function slotTime(slotMs: number, zone: string, view: CalendarView, nowMs: number): string | null {
  if (view === 'agenda') return null
  if (view === 'week' || view === 'workweek') {
    const day = dateIn(slotMs, zone)
    const time = timeIn(slotMs, zone)
    if (isPast({ local: `${day}T${time}`, zone }, nowMs)) return null
    return `${day}T${time.slice(0, 5)}`
  }
  const day = dateIn(slotMs, zone)
  const today = dateIn(nowMs, zone)
  if (day < today) return null
  if (day > today) return `${day}T09:00`
  const nine = scheduleInstant({ local: `${day}T09:00:00`, zone })
  if (nine !== null && nine > nowMs) return `${day}T09:00`
  const [hour, minute] = timeIn(nowMs, zone).split(':').map(Number)
  const next = (Math.floor((hour * 60 + minute) / 15) + 1) * 15
  if (next >= 24 * 60) return null
  const hh = String(Math.floor(next / 60)).padStart(2, '0')
  const mm = String(next % 60).padStart(2, '0')
  return `${day}T${hh}:${mm}`
}

/** The scroll position Week views open at: an hour above now, never before midnight (`HH:MM:00`). */
export function openingScroll(nowMs: number, zone: string): string {
  const [h, m] = timeIn(nowMs, zone).split(':').map(Number)
  const total = Math.max(0, h * 60 + m - 60)
  const hh = String(Math.floor(total / 60)).padStart(2, '0')
  const mm = String(total % 60).padStart(2, '0')
  return `${hh}:${mm}:00`
}
