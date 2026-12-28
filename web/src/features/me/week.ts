import type { components } from '@/api/schema'
import type { Preferences } from './usePreferences'

export type Weekday = components['schemas']['WeekdayDto']

/** The seven weekdays, Monday first. */
export const WEEKDAYS: readonly Weekday[] = [
  'monday',
  'tuesday',
  'wednesday',
  'thursday',
  'friday',
  'saturday',
  'sunday',
]

/** The weekday as a day index where Sunday is 0. */
export function dayIndex(day: Weekday): number {
  return (WEEKDAYS.indexOf(day) + 1) % 7
}

/** The weekday for a day index where Sunday is 0. */
export function weekdayAt(index: number): Weekday {
  return WEEKDAYS[(index + 6) % 7]
}

export interface Week {
  /** The first day of the week, where Sunday is 0. */
  firstDay: number
  /** The work days, ascending, where Sunday is 0. */
  workDays: number[]
}

interface WeekInfo {
  firstDay?: number
  weekend?: number[]
}

interface LocaleWithWeekInfo extends Intl.Locale {
  getWeekInfo?: () => WeekInfo
  weekInfo?: WeekInfo
}

/** Sunday, Monday to Friday: the fallback where the browser has no week info. */
function fallbackWeek(): Week {
  return { firstDay: 0, workDays: [1, 2, 3, 4, 5] }
}

/** The week the browser's language and region imply, or the fallback where it says nothing. */
export function automaticWeek(language: string): Week {
  try {
    const locale = new Intl.Locale(language) as LocaleWithWeekInfo
    const info = locale.getWeekInfo?.() ?? locale.weekInfo
    if (!info) return fallbackWeek()
    const firstDay = (info.firstDay ?? 7) % 7
    const weekend = new Set((info.weekend ?? [6, 7]).map((day) => day % 7))
    const workDays = [0, 1, 2, 3, 4, 5, 6].filter((day) => !weekend.has(day))
    return { firstDay, workDays }
  } catch {
    return fallbackWeek()
  }
}

/** The first day and work days in force: the saved setting, else the language's. */
export function weekOf(prefs: Pick<Preferences, 'week_starts_on' | 'work_days'>, language: string): Week {
  const auto = automaticWeek(language)
  return {
    firstDay: prefs.week_starts_on ? dayIndex(prefs.week_starts_on) : auto.firstDay,
    workDays: prefs.work_days ? prefs.work_days.map(dayIndex).sort((a, b) => a - b) : auto.workDays,
  }
}

/** A weekday's full name in the app's language. */
export function weekdayName(day: Weekday, localeTag: string): string {
  // 2023-01-01 was a Sunday, so adding its day index gives a date on that weekday.
  const date = new Date(Date.UTC(2023, 0, 1 + dayIndex(day)))
  return new Intl.DateTimeFormat(localeTag, { weekday: 'long', timeZone: 'UTC' }).format(date)
}
