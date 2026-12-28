import type { CSSProperties } from 'react'
import { useTranslation } from 'react-i18next'
import { cn } from 'cn'
import { STATUSES_OF, type JobStatus } from '@/features/queue/queries'
import { currentLocale } from '@/i18n'
import { formatLocale } from '@/i18n/locales'
import type { DayItem } from './queries'

const GLYPHS: Record<JobStatus, { mark: string; tone: string }> = {
  scheduled: { mark: '◇', tone: 'text-foreground' },
  publishing: { mark: '◆', tone: 'text-pink-text' },
  published: { mark: '●', tone: 'text-muted-foreground' },
  partial: { mark: '▲', tone: 'text-warn-icon' },
  failed: { mark: '✕', tone: 'text-destructive' },
  canceled: { mark: '–', tone: 'text-muted-foreground' },
}

/** A status glyph whose shape differs for every status, so status never depends on color alone. */
export function PostGlyph({ status, className }: { status: JobStatus; className?: string }) {
  const { mark, tone } = GLYPHS[status]
  return (
    <span
      data-glyph={status}
      aria-hidden="true"
      className={cn('inline-flex w-3 shrink-0 items-center justify-center text-[11px] leading-none', tone, className)}
    >
      {mark}
    </span>
  )
}

function timeLabel(scheduledAt: string, zone: string): string {
  return new Intl.DateTimeFormat(formatLocale(currentLocale()), {
    hour: 'numeric',
    minute: '2-digit',
    timeZone: zone,
  }).format(new Date(Date.parse(scheduledAt)))
}

function tintStyle(color: string | null | undefined): CSSProperties | undefined {
  return color ? { backgroundColor: `color-mix(in srgb, ${color} 16%, var(--surface))` } : undefined
}

interface Props {
  entry: DayItem
  zone: string
}

/** One post on the calendar: its status glyph, its time, and its first line of text. */
export function PostBlock({ entry, zone }: Props) {
  const { t } = useTranslation(['calendar', 'queue'])
  const { item, pending } = entry
  const time = timeLabel(item.scheduled_at, zone)
  const text = item.text_head === '' ? t('queue:noText') : item.text_head
  const status = t(`queue:jobStatus.${item.status}`)
  const finished = STATUSES_OF.finished.includes(item.status)
  return (
    <div
      data-post-block=""
      className={cn(
        'flex h-full min-w-0 items-center gap-1 overflow-hidden rounded-sm border border-line px-1.5 py-0.5 text-xs leading-4 text-foreground',
        !item.campaign_color && 'bg-raised',
        finished && 'text-muted-foreground',
        pending && 'border-dashed',
      )}
      style={tintStyle(item.campaign_color)}
    >
      <span aria-hidden="true" className="flex min-w-0 flex-1 items-center gap-1">
        <PostGlyph status={item.status} />
        <span className="shrink-0 font-mono text-[11px] tabular-nums">{time}</span>
        <bdi dir="auto" className="min-w-0 flex-1 truncate">
          {text}
        </bdi>
      </span>
      <span className="sr-only">{t('calendar:item.label', { time, text, status })}</span>
    </div>
  )
}
