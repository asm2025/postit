import type { Week } from '@/features/me/week'
import { addDays, dateIn, type Ymd, startOfDay, weekdayOf } from '@/lib/zone'
import type { DayItem } from './queries'

/** The calendar's four views. */
export type CalendarView = 'month' | 'week' | 'workweek' | 'agenda'

export const AGENDA_DAYS = 30

/** The days a view shows: the 6-week month grid, a week (Work week keeps all seven for loading), or 30 agenda days. */
export function viewDays(view: CalendarView, anchor: Ymd, firstDay: number): Ymd[] {
  if (view === 'agenda') {
    return Array.from({ length: AGENDA_DAYS }, (_, i) => addDays(anchor, i))
  }
  if (view === 'week' || view === 'workweek') {
    const offset = (weekdayOf(anchor) - firstDay + 7) % 7
    const start = addDays(anchor, -offset)
    return Array.from({ length: 7 }, (_, i) => addDays(start, i))
  }
  const first = `${anchor.slice(0, 8)}01`
  const offset = (weekdayOf(first) - firstDay + 7) % 7
  const start = addDays(first, -offset)
  return Array.from({ length: 42 }, (_, i) => addDays(start, i))
}

/** The `[from, to)` UTC instants of a run of days in `zone`. */
export function rangeOf(days: Ymd[], zone: string): { from: string; to: string } {
  const first = days[0]
  const after = addDays(days[days.length - 1], 1)
  return {
    from: new Date(startOfDay(first, zone)).toISOString(),
    to: new Date(startOfDay(after, zone)).toISOString(),
  }
}

/** The anchor after moving one step in the view's unit. */
export function shiftAnchor(view: CalendarView, anchor: Ymd, step: -1 | 1): Ymd {
  if (view === 'week' || view === 'workweek') return addDays(anchor, 7 * step)
  if (view === 'agenda') return addDays(anchor, AGENDA_DAYS * step)
  const [y, m] = anchor.split('-').map(Number)
  return new Date(Date.UTC(y, m - 1 + step, 1)).toISOString().slice(0, 10)
}

/** The first and last day the toolbar title names: for the work week, its first and last work day. */
export function periodDays(view: CalendarView, anchor: Ymd, week: Week): { first: Ymd; last: Ymd } {
  if (view === 'month') {
    const first = `${anchor.slice(0, 8)}01`
    const [y, m] = anchor.split('-').map(Number)
    const next = new Date(Date.UTC(y, m, 1)).toISOString().slice(0, 10)
    return { first, last: addDays(next, -1) }
  }
  if (view === 'week' || view === 'workweek') {
    const days = viewDays(view, anchor, week.firstDay)
    const shown = view === 'workweek' ? days.filter((day) => week.workDays.includes(weekdayOf(day))) : days
    const first = shown[0] ?? days[0]
    const last = shown[shown.length - 1] ?? days[days.length - 1]
    return { first, last }
  }
  return { first: anchor, last: addDays(anchor, AGENDA_DAYS - 1) }
}

/** The posts that fall on a day of the week hidden by the work days. */
export function hiddenPosts(items: DayItem[], days: Ymd[], week: Week, zone: string): number {
  const hidden = new Set(days.filter((day) => !week.workDays.includes(weekdayOf(day))))
  let count = 0
  for (const { item } of items) {
    if (hidden.has(dateIn(Date.parse(item.scheduled_at), zone))) count += 1
  }
  return count
}
