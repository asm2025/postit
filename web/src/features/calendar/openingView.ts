import type { CalendarView } from './range'

const STORAGE_KEY = 'postit.calendarView'
const VIEWS: readonly CalendarView[] = ['month', 'week', 'workweek', 'agenda']

function isView(value: string | null): value is CalendarView {
  return value !== null && (VIEWS as readonly string[]).includes(value)
}

/** The view the calendar opens in: the URL wins, then the remembered view, and Agenda below the wide layout. */
export function openingView(param: string | null, wide: boolean): CalendarView {
  if (isView(param)) return param
  if (!wide) return 'agenda'
  try {
    const saved = localStorage.getItem(STORAGE_KEY)
    if (isView(saved)) return saved
  } catch {
    /* blocked storage: open Month */
  }
  return 'month'
}

/** Remembers the last view chosen on the wide layout; a narrow layout leaves the remembered one alone. */
export function rememberView(view: CalendarView, wide: boolean): void {
  if (!wide) return
  try {
    localStorage.setItem(STORAGE_KEY, view)
  } catch {
    /* blocked storage: nothing to remember */
  }
}
