import { useQueryClient } from '@tanstack/react-query'
import { useState, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { useSearchParams } from 'react-router'
import { messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import type { ScheduleValue } from '@/components/kit/ScheduleInput'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Button } from '@/components/ui/button'
import { useAllAccounts } from '@/features/accounts/queries'
import { useCampaigns } from '@/features/campaigns/queries'
import { ErrorScreen } from '@/features/me/StatusScreens'
import { usePreferences } from '@/features/me/usePreferences'
import { RescheduleDialog } from '@/features/queue/RescheduleDialog'
import { currentLocale } from '@/i18n'
import { formatLocale } from '@/i18n/locales'
import { useClock, useNow } from '@/lib/clock'
import { dateIn, isYmd, moveToDay, type Ymd } from '@/lib/zone'
import { useCanActOnJob } from '@/workspace/useJobActions'
import { useWsKey } from '@/workspace/keys'
import { AgendaView } from './AgendaView'
import { CalendarItem as CalendarItemRow, type DayItem } from './CalendarItem'
import { CalendarToolbar } from './CalendarToolbar'
import { DayMore } from './DayMore'
import { CalendarDnd, DragHandle, DroppableDay, canDropOn, useDropFocus } from './dnd'
import { MonthView } from './MonthView'
import {
  applyPending,
  useCalendarRanges,
  useMoveCalendarItem,
  usePendingMoves,
  type CalendarItem,
  type MoveResult,
} from './queries'
import { agendaChunks, firstDayOfWeek, rangeOf, shiftAnchor, viewDays, type CalendarView } from './range'
import { WeekView } from './WeekView'
import { cn } from 'cn'

function parseView(raw: string | null): CalendarView {
  return raw === 'week' || raw === 'agenda' ? raw : 'month'
}

function parseDate(raw: string | null): Ymd | null {
  return raw && isYmd(raw) ? raw : null
}

function dayLabel(ymd: Ymd, localeTag: string): string {
  return new Intl.DateTimeFormat(localeTag, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    timeZone: 'UTC',
  }).format(new Date(`${ymd}T00:00:00Z`))
}

interface MoveDialog {
  jobId: string
  initial?: ScheduleValue
  violations?: Violation[]
}

/** The calendar page: month, week, and agenda views over the calendar REST range. */
export function CalendarPage() {
  const { t } = useTranslation(['calendar', 'common', 'queue'])
  const [params, setParams] = useSearchParams()
  const prefs = usePreferences()
  const campaigns = useCampaigns({ includeArchived: true, page: 1, pageSize: 100 })
  const accounts = useAllAccounts({ includeDisconnected: true })
  const canMove = useCanActOnJob()
  const qc = useQueryClient()
  const key = useWsKey()
  const clock = useClock()
  const now = useNow(60_000)
  const move = useMoveCalendarItem()
  const [lines, setLines] = useState<ReactNode[]>([])
  const [dialog, setDialog] = useState<MoveDialog | null>(null)
  const [etags, setEtags] = useState<Map<string, string>>(() => new Map())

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
  if (agendaState.key !== stateKey) setAgendaState({ key: stateKey, count: 1 })
  const agendaCount = agendaState.key === stateKey ? agendaState.count : 1

  const agendaDays = view === 'agenda' ? agendaChunks(date, agendaCount) : []
  const days = view === 'agenda' ? agendaDays.flat() : viewDays(view, date, weekStart, 0)
  const ranges = view === 'agenda' ? agendaDays.map((chunk) => rangeOf(chunk, zone)) : [rangeOf(days, zone)]

  const cal = useCalendarRanges(ready ? ranges : [])
  const pending = usePendingMoves()
  const keepFocus = useDropFocus(pending, cal.items, zone)

  // Remember each job's newest tag while it is loaded, so a dialog can still send one after a refetch drops it.
  const etagsStale = cal.items.some((item) => etags.get(item.job_id) !== item.etag)
  if (etagsStale) {
    const next = new Map(etags)
    for (const item of cal.items) next.set(item.job_id, item.etag)
    setEtags(next)
  }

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
    void qc.refetchQueries({ queryKey: key('publishJobs', 'calendar'), type: 'active' })
  }

  const from = ranges[0]?.from ?? ''
  const to = ranges[ranges.length - 1]?.to ?? ''
  const visible = applyPending(cal.items, pending, from, to).filter(({ item }) => {
    if (campaign === '') return true
    if (campaign === 'none') return item.campaign_id == null
    return item.campaign_id === campaign
  })

  const openMove = (item: CalendarItem) => {
    setDialog({ jobId: item.job_id })
  }

  const applyResult = (item: CalendarItem, target: Ymd, result: MoveResult) => {
    if (result.kind === 'moved') {
      const day = dayLabel(target, localeTag)
      setLines((prev) => [
        ...prev,
        t('calendar:moved', { day }),
        ...(result.held > 0 ? [t('queue:reschedule.held', { count: result.held })] : []),
      ])
    } else if (result.kind === 'started') {
      setLines((prev) => [...prev, t('calendar:started')])
    } else if (result.kind === 'changed') {
      setLines((prev) => [...prev, t('calendar:changed')])
    } else if (result.kind === 'refused') {
      setLines((prev) => [
        ...prev,
        result.violations.length > 0 ? (
          <ViolationList violations={result.violations} accounts={accounts.data ?? []} />
        ) : (
          result.message
        ),
      ])
    } else if (result.kind === 'offline') {
      setLines((prev) => [...prev, result.message])
    } else {
      setDialog({
        jobId: item.job_id,
        initial: moveToDay(item.scheduled_at, zone, target),
        violations: result.violations,
      })
    }
  }

  const drop = (item: CalendarItem, target: Ymd) => {
    if (item.status !== 'scheduled' || !canMove) return
    if (!canDropOn(item, target, todayYmd, zone, clock.now())) return
    keepFocus(item.job_id)
    void move.mutateAsync({ item, target, zone }).then((result) => {
      applyResult(item, target, result)
    })
  }

  const renderDay = (ymd: Ymd, dayItems: DayItem[]) => {
    const cell = (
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
    return view === 'agenda' ? (
      <div data-day={ymd} className="flex flex-col">
        {cell}
      </div>
    ) : (
      <DroppableDay ymd={ymd}>{cell}</DroppableDay>
    )
  }

  const replaceOnError = cal.error != null && cal.items.length === 0 && !cal.isPending
  const dialogItem = dialog ? cal.items.find((i) => i.job_id === dialog.jobId) : undefined
  const dialogEtag = dialog ? (dialogItem?.etag ?? etags.get(dialog.jobId) ?? null) : null
  const dialogLabel = dialogItem
    ? new Intl.DateTimeFormat(localeTag, {
        dateStyle: 'medium',
        timeStyle: 'short',
        timeZone: zone,
      }).format(new Date(dialogItem.scheduled_at))
    : ''

  return (
    <div data-testid="calendar" className="flex flex-1 flex-col gap-6">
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

      {lines.length > 0 && (
        <ul role="status" className="rounded-xl border border-line bg-raised px-4 py-2 text-sm">
          {lines.map((line, i) => (
            <li key={i}>{line}</li>
          ))}
        </ul>
      )}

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
          {!cal.isPending && visible.length === 0 && (
            <p className="text-sm text-muted-foreground">{t('calendar:empty')}</p>
          )}
          <CalendarDnd view={view} zone={zone} todayYmd={todayYmd} nowMs={now} onDrop={drop}>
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
          </CalendarDnd>
        </>
      )}

      <RescheduleDialog
        open={dialog !== null}
        onOpenChange={(open) => {
          if (!open) setDialog(null)
        }}
        jobId={dialog?.jobId ?? ''}
        etag={dialogEtag}
        zone={zone}
        currentLabel={dialogLabel}
        initial={dialog?.initial}
        initialViolations={dialog?.violations}
        onMoved={(outcome) => {
          setDialog(null)
          if (outcome.failed.length > 0) {
            setLines((prev) => [...prev, t('queue:reschedule.held', { count: outcome.failed.length })])
          }
        }}
      />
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
      className={cn('flex min-h-28 flex-1 flex-col gap-1 rounded-lg border border-line p-2', isToday && 'border-pink')}
    >
      <div className="text-xs font-medium text-muted-foreground">{label}</div>
      {shown.map(({ item, pending }) => (
        <CalendarItemRow
          key={item.job_id}
          item={item}
          zone={zone}
          pending={pending}
          stacked={view !== 'agenda'}
          handle={canMove && item.status === 'scheduled' && view !== 'agenda' ? <DragHandle item={item} /> : undefined}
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
