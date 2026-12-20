import { useTranslation } from 'react-i18next'
import { dateLabel, formatBytes, greeting, relativeTime } from '@/lib/format'
import { currentLocale } from './index'
import { formatLocale } from './locales'

/** Locale-aware formatting for the on-screen language; re-renders on a language change. */
export function useFormat() {
  useTranslation()
  const locale = currentLocale()
  const tag = formatLocale(locale)
  return {
    locale,
    number: (n: number): string => new Intl.NumberFormat(tag).format(n),
    bytes: (n: number): string => formatBytes(n, locale),
    date: (iso: string, opts: Intl.DateTimeFormatOptions = { dateStyle: 'medium' }): string =>
      new Intl.DateTimeFormat(tag, opts).format(new Date(iso)),
    dateTime: (iso: string): string =>
      new Intl.DateTimeFormat(tag, { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(iso)),
    /** A moment in a named zone, with the zone shown (`Dec 20, 2026, 8:47 PM UTC`), so it never reads as the browser's. */
    zoned: (iso: string, timeZone: string): string =>
      new Intl.DateTimeFormat(tag, {
        year: 'numeric',
        month: 'short',
        day: 'numeric',
        hour: 'numeric',
        minute: '2-digit',
        timeZone,
        timeZoneName: 'short',
      }).format(new Date(iso)),
    relative: (iso: string, now?: Date): string => relativeTime(iso, locale, now),
    greeting: (now?: Date): string => greeting(locale, now),
    dateLabel: (now?: Date): string => dateLabel(locale, now),
  }
}
