import { useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { useSearchParams } from 'react-router'
import { messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { Button } from '@/components/ui/button'
import { useCampaigns } from '@/features/campaigns/queries'
import { ErrorScreen } from '@/features/me/StatusScreens'
import { usePreferences } from '@/features/me/usePreferences'
import { currentLocale } from '@/i18n'
import { formatLocale } from '@/i18n/locales'
import { useNow } from '@/lib/clock'
import { dateIn, type Ymd } from '@/lib/zone'
import { useCanActOnJob } from '@/workspace/useJobActions'
import { useWsKey } from '@/workspace/keys'
import { AgendaView } from './AgendaView'
import { CalendarItem as CalendarItemRow, type DayItem } from './CalendarItem'
import { CalendarToolbar } from './CalendarToolbar'
import { DayMore } from './DayMore'
import { MonthView } from './MonthView'
import { applyPending, useCalendarRanges, usePendingMoves, type CalendarItem } from './queries'
import { agendaChunks, firstDayOfWeek, rangeOf, shiftAnchor, viewDays, type CalendarView } from './range'
import { WeekView } from './WeekView'
import { cn } from 'cn'

function parseView(raw: string | null): CalendarView {
  return raw === 'week' || raw === 'agenda' ? raw : 'month'
}

function parseDate(raw: string | null): Ymd | null {
  return raw && /^\d{4}-\d{2}-\d{2}$/.test(raw) ? raw : null
}

/** The calendar page: month, week, and agenda views over the calendar REST range. */
export function CalendarPage() {
  const { t } = useTranslation(['calendar', 'common'])
  const [params, setParams] = useSearchParams()
  const prefs = usePreferences()
  const campaigns = useCampaigns({ includeArchived: true, page: 1, pageSize: 100 })
  const canMove = useCanActOnJob()
  const qc = useQueryClient()
  const key = useWsKey()
  const now = useNow(60_000)
  const [, setMoveTarget] = useState<CalendarItem | null>(null)

  const localeTag = formatLocale(currentLocale())
  const weekStart = firstDayOfWeek(localeTag)
  const view = parseView(params.get('view'))
  const ready = !prefs.isPending && !prefs.isError
  const zone = prefs.data?.timezone ?? 'UTC'
  const todayYmd = dateIn(now, zone)
  const date = parseDate(params.get('date')) ?? todayYmd
  const campaign = params.get('campaign') ?? ''

  const stateKey = `${view}:${date}`
  const [agendaState, setAgendaState] = useState<{ key: string; count: number }>({ key: stateKey, count: 1 })
  const agendaCount = agendaState.key === stateKey ? agendaState.count : 1

  const agendaDays = view === 'agenda' ? agendaChunks(date, agendaCount) : []
  const days = view === 'agenda' ? agendaDays.flat() : viewDays(view, date, weekStart, 0)
  const ranges = view === 'agenda' ? agendaDays.map((chunk) => rangeOf(chunk, zone)) : [rangeOf(days, zone)]

  const cal = useCalendarRanges(ready ? ranges : [])
  const pending = usePendingMoves()

  if (prefs.isPending) return null
  if (prefs.isError) {
    return (
      <ErrorScreen
        message={messageFor(prefs.error)}
        onRetry={() => {
          void prefs.refetch()
        }}
      />
    )
  }

  const setParam = (name: string, value: string | undefined) => {
    const next = new URLSearchParams(params)
    if (value === undefined || value === '') next.delete(name)
    else next.set(name, value)
    setParams(next)
  }
  const step = (direction: -1 | 0 | 1) => {
    setParam('date', direction === 0 ? todayYmd : shiftAnchor(view, date, direction))
  }
  const setView = (next: CalendarView) => {
    setParam('view', next === 'month' ? undefined : next)
  }
  const setCampaign = (value: string) => {
    setParam('campaign', value)
  }
  const retry = () => {
    void qc.refetchQueries({ queryKey: key('publishJobs', 'calendar') })
  }

  const from = ranges[0]?.from ?? ''
  const to = ranges[ranges.length - 1]?.to ?? ''
  const visible = applyPending(cal.items, pending, from, to).filter(({ item }) => {
    if (campaign === '') return true
    if (campaign === 'none') return item.campaign_id == null
    return item.campaign_id === campaign
  })

  const openMove = (item: CalendarItem) => {
    setMoveTarget(item)
  }

  const renderDay = (ymd: Ymd, dayItems: DayItem[]) => (
    <DayCell
      ymd={ymd}
      view={view}
      items={dayItems}
      zone={zone}
      localeTag={localeTag}
      isToday={ymd === todayYmd}
      canMove={canMove}
      onMove={openMove}
    />
  )

  const replaceOnError = cal.error != null && cal.items.length === 0 && !cal.isPending

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('calendar:title')}>
        <CalendarToolbar
          view={view}
          date={date}
          zone={zone}
          localeTag={localeTag}
          weekStart={weekStart}
          agendaCount={agendaCount}
          campaign={campaign}
          campaigns={campaigns.data?.data ?? []}
          onStep={step}
          onView={setView}
          onCampaign={setCampaign}
        />
      </PageHeader>

      {replaceOnError ? (
        <div className="flex flex-col items-start gap-2">
          <ErrorText error={cal.error} />
          <Button type="button" variant="outline" onClick={retry}>
            {t('common:actions.retry')}
          </Button>
        </div>
      ) : (
        <>
          {cal.error != null && <ErrorText error={cal.error} />}
          {visible.length === 0 && <p className="text-sm text-muted-foreground">{t('calendar:empty')}</p>}
          {view === 'month' && (
            <MonthView days={days} items={visible} zone={zone} localeTag={localeTag} renderDay={renderDay} />
          )}
          {view === 'week' && (
            <WeekView days={days} items={visible} zone={zone} localeTag={localeTag} renderDay={renderDay} />
          )}
          {view === 'agenda' && (
            <AgendaView
              days={days}
              items={visible}
              zone={zone}
              renderDay={renderDay}
              onShowMore={() => {
                setAgendaState({ key: stateKey, count: agendaCount + 1 })
              }}
            />
          )}
        </>
      )}
    </div>
  )
}

interface DayCellProps {
  ymd: Ymd
  view: CalendarView
  items: DayItem[]
  zone: string
  localeTag: string
  isToday: boolean
  canMove: boolean
  onMove: (item: CalendarItem) => void
}

function DayCell({ ymd, view, items, zone, localeTag, isToday, canMove, onMove }: DayCellProps) {
  const { t } = useTranslation('calendar')
  const asDate = new Date(`${ymd}T00:00:00Z`)
  const label =
    view === 'agenda'
      ? new Intl.DateTimeFormat(localeTag, {
          weekday: 'short',
          month: 'short',
          day: 'numeric',
          timeZone: 'UTC',
        }).format(asDate)
      : new Intl.DateTimeFormat(localeTag, { day: 'numeric', timeZone: 'UTC' }).format(asDate)
  const shown = view === 'month' && items.length > 3 ? items.slice(0, 3) : items
  return (
    <div
      data-day={ymd}
      className={cn('flex min-h-28 flex-col gap-1 rounded-lg border border-line p-2', isToday && 'border-pink')}
    >
      <div className="text-xs font-medium text-muted-foreground">{label}</div>
      {shown.map(({ item, pending }) => (
        <CalendarItemRow
          key={item.job_id}
          item={item}
          zone={zone}
          pending={pending}
          onMove={
            canMove && item.status === 'scheduled'
              ? () => {
                  onMove(item)
                }
              : undefined
          }
        />
      ))}
      {view === 'month' && items.length > 3 && (
        <DayMore
          label={t('more', { count: items.length - 3 })}
          items={items}
          zone={zone}
          canMove={canMove}
          onMove={onMove}
        />
      )}
    </div>
  )
}
