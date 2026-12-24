import { MoreHorizontal } from 'lucide-react'
import type { CSSProperties, ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { PlatformBadge } from '@/components/kit/PlatformBadge'
import { Button } from '@/components/ui/button'
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from '@/components/ui/dropdown-menu'
import { useAllAccounts } from '@/features/accounts/queries'
import { jobStatusTone } from '@/features/queue/statusTone'
import { usePlatforms } from '@/features/platforms/queries'
import { currentLocale } from '@/i18n'
import { formatLocale } from '@/i18n/locales'
import { dateIn, type Ymd } from '@/lib/zone'
import { cn } from 'cn'
import type { CalendarItem as CalendarItemDto } from './queries'

export interface DayItem {
  item: CalendarItemDto
  pending: boolean
}

/** The items of a view, grouped by their day in `zone`. */
export function groupByDay(items: DayItem[], zone: string): Map<Ymd, DayItem[]> {
  const out = new Map<Ymd, DayItem[]>()
  for (const entry of items) {
    const day = dateIn(Date.parse(entry.item.scheduled_at), zone)
    const list = out.get(day) ?? []
    list.push(entry)
    out.set(day, list)
  }
  return out
}

const MUTED = new Set(['published', 'canceled', 'failed', 'partial'])

interface Props {
  item: CalendarItemDto
  zone: string
  pending?: boolean
  handle?: ReactNode
  onMove?: () => void
}

/** One post on the calendar: its time, text, status tone, and actions. */
export function CalendarItem({ item, zone, pending = false, handle, onMove }: Props) {
  const { t } = useTranslation(['calendar', 'queue'])
  const tag = formatLocale(currentLocale())
  const time = new Intl.DateTimeFormat(tag, {
    hour: 'numeric',
    minute: '2-digit',
    timeZone: zone,
  }).format(new Date(Date.parse(item.scheduled_at)))
  const text = item.text_head === '' ? t('queue:noText') : item.text_head
  const status = t(`queue:jobStatus.${item.status}`)
  const accounts = useAllAccounts({ includeDisconnected: true })
  const platforms = usePlatforms()
  const muted = MUTED.has(item.status) || pending
  const tone = item.campaign_color ? 'bg-surface' : jobStatusTone(item.status)
  const style: CSSProperties | undefined = item.campaign_color
    ? { borderInlineStartColor: item.campaign_color }
    : undefined

  return (
    <div
      aria-busy={pending || undefined}
      className={cn(
        'flex items-center gap-1.5 rounded-lg border border-line border-s-4 px-2 py-1 text-sm',
        tone,
        muted && 'opacity-60',
      )}
      style={style}
    >
      {handle}
      <Link
        to={`/publish-jobs/${item.job_id}`}
        aria-label={t('calendar:item.label', { time, text, status })}
        className="flex min-w-0 flex-1 items-center gap-1.5"
      >
        <span className="shrink-0 tabular-nums">{time}</span>
        <bdi dir="auto" className="truncate">
          {text}
        </bdi>
      </Link>
      <span className="flex flex-none items-center gap-1">
        {item.account_ids.map((id) => {
          const account = accounts.data?.find((a) => a.id === id)
          const platform = account ? platforms.data?.find((p) => p.platform === account.platform) : undefined
          return (
            <span key={id} title={account?.display_name} className="inline-flex">
              {platform ? <PlatformBadge platform={platform} size="sm" showName={false} /> : null}
              <span className="sr-only">{account?.display_name ?? id}</span>
            </span>
          )
        })}
      </span>
      {onMove && (
        <DropdownMenu>
          <DropdownMenuTrigger asChild>
            <Button type="button" variant="ghost" size="icon-sm" aria-label={t('calendar:item.actions', { text })}>
              <MoreHorizontal aria-hidden="true" />
            </Button>
          </DropdownMenuTrigger>
          <DropdownMenuContent align="end">
            <DropdownMenuItem onSelect={onMove}>{t('calendar:move.menu')}</DropdownMenuItem>
          </DropdownMenuContent>
        </DropdownMenu>
      )}
    </div>
  )
}
