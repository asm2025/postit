import type { CSSProperties } from 'react'
import { STATUSES_OF, type JobStatus } from '@/features/queue/queries'
import { currentLocale } from '@/i18n'
import { formatLocale } from '@/i18n/locales'

/** The block's tint: the campaign's color mixed into the surface; callers use raised when there is none. */
export function tintStyle(color: string | null | undefined): CSSProperties | undefined {
  return color ? { backgroundColor: `color-mix(in srgb, ${color} 16%, var(--surface))` } : undefined
}

function formatTime(scheduledAt: string, zone: string, options: Intl.DateTimeFormatOptions): string {
  return new Intl.DateTimeFormat(formatLocale(currentLocale()), { ...options, timeZone: zone }).format(
    new Date(Date.parse(scheduledAt)),
  )
}

/** The time of day of a calendar entry, in the calendar's zone. */
export function postTime(scheduledAt: string, zone: string): string {
  return formatTime(scheduledAt, zone, { hour: 'numeric', minute: '2-digit' })
}

/** The weekday, date, and time of a post, in the calendar's zone. */
export function postDateTime(scheduledAt: string, zone: string): string {
  return formatTime(scheduledAt, zone, {
    weekday: 'short',
    month: 'short',
    day: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
  })
}

/** A post's link, only when its scheme is http or https; any other scheme is refused. */
export function safeLink(link: string | null | undefined): string | null {
  if (!link) return null
  try {
    const url = new URL(link)
    return url.protocol === 'http:' || url.protocol === 'https:' ? link : null
  } catch {
    return null
  }
}

/** Whether a job status has finished: published, partial, failed, or canceled. */
export function isFinished(status: JobStatus): boolean {
  return STATUSES_OF.finished.includes(status)
}
