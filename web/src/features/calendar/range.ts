import { addDays, type Ymd, startOfDay, weekdayOf } from '@/lib/zone'

/** The calendar's three views. */
export type CalendarView = 'month' | 'week' | 'agenda'

export const AGENDA_CHUNK = 30

interface WeekInfo {
  firstDay?: number
}

interface LocaleWithWeekInfo extends Intl.Locale {
  getWeekInfo?: () => WeekInfo
  weekInfo?: WeekInfo
}

/** The first day of the week for a locale tag, where 0 is Sunday; Sunday when unknown. */
export function firstDayOfWeek(localeTag: string): number {
  const locale = new Intl.Locale(localeTag) as LocaleWithWeekInfo
  const first = locale.getWeekInfo?.().firstDay ?? locale.weekInfo?.firstDay ?? 7
  return first % 7
}

/** The days a view shows: the 6-week month grid, the week holding the anchor, or an agenda span. */
export function viewDays(view: CalendarView, anchor: Ymd, weekStart: number, agendaDays: number): Ymd[] {
  if (view === 'agenda') {
    return Array.from({ length: agendaDays }, (_, i) => addDays(anchor, i))
  }
  if (view === 'week') {
    const offset = (weekdayOf(anchor) - weekStart + 7) % 7
    const start = addDays(anchor, -offset)
    return Array.from({ length: 7 }, (_, i) => addDays(start, i))
  }
  const first = `${anchor.slice(0, 8)}01`
  const offset = (weekdayOf(first) - weekStart + 7) % 7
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

/** `count` consecutive 30-day spans from the anchor, each its own request. */
export function agendaChunks(anchor: Ymd, count: number): Ymd[][] {
  return Array.from({ length: count }, (_, chunk) => {
    const start = addDays(anchor, chunk * AGENDA_CHUNK)
    return Array.from({ length: AGENDA_CHUNK }, (_, i) => addDays(start, i))
  })
}

/** The anchor after moving one step in the view's unit. */
export function shiftAnchor(view: CalendarView, anchor: Ymd, step: -1 | 1): Ymd {
  if (view === 'week') return addDays(anchor, 7 * step)
  if (view === 'agenda') return addDays(anchor, AGENDA_CHUNK * step)
  const [y, m] = anchor.split('-').map(Number)
  return new Date(Date.UTC(y, m - 1 + step, 1)).toISOString().slice(0, 10)
}

/** The first and last day the toolbar title names. */
export function periodDays(
  view: CalendarView,
  anchor: Ymd,
  weekStart: number,
  agendaCount: number,
): { first: Ymd; last: Ymd } {
  if (view === 'month') {
    const first = `${anchor.slice(0, 8)}01`
    const [y, m] = anchor.split('-').map(Number)
    const next = new Date(Date.UTC(y, m, 1)).toISOString().slice(0, 10)
    return { first, last: addDays(next, -1) }
  }
  if (view === 'week') {
    const days = viewDays('week', anchor, weekStart, 0)
    return { first: days[0], last: days[days.length - 1] }
  }
  return { first: anchor, last: addDays(anchor, agendaCount * AGENDA_CHUNK - 1) }
}
