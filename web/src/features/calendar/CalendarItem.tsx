import { useDraggable, type DraggableAttributes, type DraggableSyntheticListeners } from '@dnd-kit/core'
import { MoreHorizontal } from 'lucide-react'
import { createContext, useId, type CSSProperties, type ReactNode } from 'react'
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

/* eslint-disable react-hooks/refs -- dnd-kit's useDraggable result mixes render values with its node ref; the row draws its transform and forwards listeners and attributes to the handle. */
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

interface RowDrag {
  attributes: DraggableAttributes
  isDragging: boolean
  listeners: DraggableSyntheticListeners
  setActivatorNodeRef: (element: HTMLElement | null) => void
  setNodeRef: (element: HTMLElement | null) => void
  transform: { x: number; y: number } | null
}

/** The drag activator API shared from a row to its handle, so only the handle starts a drag. */
export interface CalendarItemDragApi {
  setActivatorNodeRef: (element: HTMLElement | null) => void
  listeners: DraggableSyntheticListeners
  attributes: DraggableAttributes
}

export const CalendarItemDragContext = createContext<CalendarItemDragApi | null>(null)

interface Props {
  item: CalendarItemDto
  zone: string
  pending?: boolean
  /** For a narrow day cell: the time and text above, the handle, badges, and menu below. */
  stacked?: boolean
  handle?: ReactNode
  onMove?: () => void
}

/** One post on the calendar: its time, text, status tone, and actions. */
export function CalendarItem({ item, zone, pending = false, stacked = false, handle, onMove }: Props) {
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
  const dragId = useId()
  const drag = useDraggable({
    id: `calendar-item-${dragId}`,
    data: { item },
    disabled: !handle || pending,
    attributes: { roleDescription: t('calendar:drag.role') },
  }) as unknown as RowDrag
  const style: CSSProperties = {
    ...(item.campaign_color ? { borderInlineStartColor: item.campaign_color } : {}),
    ...(drag.transform
      ? {
          transform: `translate3d(${String(drag.transform.x)}px, ${String(drag.transform.y)}px, 0)`,
          zIndex: drag.isDragging ? 1 : undefined,
        }
      : {}),
  }
  const dragApi: CalendarItemDragApi | null = handle
    ? {
        setActivatorNodeRef: drag.setActivatorNodeRef,
        listeners: drag.listeners,
        attributes: drag.attributes,
      }
    : null

  const link = (
    <Link
      to={`/publish-jobs/${item.job_id}`}
      aria-label={t('calendar:item.label', { time, text, status })}
      className={cn('flex min-w-0', stacked ? 'flex-col' : 'flex-1 items-center gap-1.5')}
    >
      <span className="shrink-0 tabular-nums">{time}</span>
      <bdi dir="auto" className={stacked ? 'line-clamp-2 wrap-anywhere' : 'truncate'}>
        {text}
      </bdi>
    </Link>
  )
  const badges = (
    <span className={cn('flex items-center gap-1', stacked ? 'min-w-0 flex-1 flex-wrap' : 'flex-none')}>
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
  )
  const menu = onMove && (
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
  )

  return (
    <CalendarItemDragContext.Provider value={dragApi}>
      <div
        ref={drag.setNodeRef}
        data-calendar-item={item.job_id}
        aria-busy={pending || undefined}
        className={cn(
          'flex rounded-lg border border-line border-s-4 px-2 py-1 text-sm',
          stacked ? 'flex-col gap-0.5' : 'items-center gap-1.5',
          tone,
          muted && 'opacity-60',
        )}
        style={style}
      >
        {stacked ? (
          <>
            {link}
            <div className="flex items-center gap-1">
              {handle}
              {badges}
              {menu}
            </div>
          </>
        ) : (
          <>
            {handle}
            {link}
            {badges}
            {menu}
          </>
        )}
      </div>
    </CalendarItemDragContext.Provider>
  )
}
