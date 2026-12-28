import { scheduleInstant } from '@/components/kit/ScheduleInput'
import { dateIn, timeIn } from '@/lib/zone'
import type { CalendarView } from './range'

export interface WallTime {
  local: string
  zone: string
}

const WALL_DAY = 24 * 60 * 60 * 1000
const QUARTER_HOUR = 15 * 60 * 1000

/** Moves a post's wall-clock time by a drag distance, keeping a time a clock change skips for the server to refuse. */
export function dragTarget(scheduledAt: string, zone: string, delta: { days: number; milliseconds: number }): WallTime {
  const at = Date.parse(scheduledAt)
  const [y, m, d] = dateIn(at, zone).split('-').map(Number)
  const [h, min, s] = timeIn(at, zone).split(':').map(Number)
  const wall = Date.UTC(y, m - 1, d, h, min, s) + delta.days * WALL_DAY + delta.milliseconds
  const iso = new Date(wall).toISOString()
  return { local: `${iso.slice(0, 10)}T${iso.slice(11, 19)}`, zone }
}

/** Whether a wall time is at or before `nowMs`. */
export function isPast(at: WallTime, nowMs: number): boolean {
  const ms = scheduleInstant(at)
  return ms === null || ms <= nowMs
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
  const candidate =
    nine !== null && nine > nowMs ? nine : Math.floor(nowMs / QUARTER_HOUR) * QUARTER_HOUR + QUARTER_HOUR
  if (dateIn(candidate, zone) !== day) return null
  return `${day}T${timeIn(candidate, zone).slice(0, 5)}`
}

/** The scroll position Week views open at: an hour above now, never before midnight (`HH:MM:00`). */
export function openingScroll(nowMs: number, zone: string): string {
  const [h, m] = timeIn(nowMs, zone).split(':').map(Number)
  const total = Math.max(0, h * 60 + m - 60)
  const hh = String(Math.floor(total / 60)).padStart(2, '0')
  const mm = String(total % 60).padStart(2, '0')
  return `${hh}:${mm}:00`
}
