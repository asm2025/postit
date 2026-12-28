import { useQueryClient } from '@tanstack/react-query'
import { useRef, useState, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { useNavigate, useSearchParams } from 'react-router'
import { messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import type { ScheduleValue } from '@/components/kit/ScheduleInput'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Button } from '@/components/ui/button'
import { useAllAccounts } from '@/features/accounts/queries'
import { useCampaigns } from '@/features/campaigns/queries'
import { ErrorScreen } from '@/features/me/StatusScreens'
import { effectiveZone } from '@/features/me/timeZones'
import { usePreferences } from '@/features/me/usePreferences'
import { weekOf } from '@/features/me/week'
import { RescheduleDialog } from '@/features/queue/RescheduleDialog'
import { currentLocale } from '@/i18n'
import { formatLocale } from '@/i18n/locales'
import { useClock, useNow } from '@/lib/clock'
import { useMediaQuery } from '@/lib/useMediaQuery'
import { dateIn, isYmd, type Ymd } from '@/lib/zone'
import { useCanActOnJob } from '@/workspace/useJobActions'
import { useAccess } from '@/workspace/useAccess'
import { useWsKey } from '@/workspace/keys'
import { CalendarGrid } from './CalendarGrid'
import { CalendarToolbar } from './CalendarToolbar'
import { isPast, type WallTime } from './moves'
import { openingView, rememberView } from './openingView'
import { PostDetails } from './PostDetails'
import { PostMenu } from './PostMenu'
import {
  applyPending,
  useCalendarRanges,
  useMoveCalendarItem,
  usePendingMoves,
  type CalendarItem,
  type MoveResult,
} from './queries'
import { hiddenPosts, rangeOf, shiftAnchor, viewDays, type CalendarView } from './range'

function parseDate(raw: string | null): Ymd | null {
  return raw && isYmd(raw) ? raw : null
}

/** The day and time of a wall-clock target, for the "Moved to …" result line. */
function wallTimeLabel(at: WallTime, localeTag: string): string {
  const local = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?$/.test(at.local) ? at.local : ''
  if (local === '') return at.local
  const parsed = new Date(`${local.length === 16 ? `${local}:00` : local}Z`)
  if (Number.isNaN(parsed.getTime())) return at.local
  return new Intl.DateTimeFormat(localeTag, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
    timeZone: 'UTC',
  }).format(parsed)
}

/** What happened to one post, shown in the status region. */
interface ResultLine {
  post: string
  body: ReactNode
}

interface MoveDialog {
  jobId: string
  /** The post's text, for the result line. */
  post: string
  initial?: ScheduleValue
  violations?: Violation[]
}

interface DetailsState {
  jobId: string
  anchor: DOMRect
}

interface MenuState {
  jobId: string
  at: { x: number; y: number }
  block: HTMLElement
}

/** The calendar page: month, week, work week, and agenda views over the calendar REST range. */
export function CalendarPage() {
  const { t } = useTranslation(['calendar', 'common', 'queue'])
  const [params, setParams] = useSearchParams()
  const navigate = useNavigate()
  const prefs = usePreferences()
  const campaigns = useCampaigns({ includeArchived: true, page: 1, pageSize: 100 })
  const accounts = useAllAccounts({ includeDisconnected: true })
  const canMove = useCanActOnJob()
  const access = useAccess()
  const qc = useQueryClient()
  const key = useWsKey()
  const clock = useClock()
  const now = useNow(60_000)
  const wide = useMediaQuery('(min-width: 960px)')
  const move = useMoveCalendarItem()
  const [lines, setLines] = useState<ResultLine[]>([])
  const [dialog, setDialog] = useState<MoveDialog | null>(null)
  const [details, setDetails] = useState<DetailsState | null>(null)
  const [menu, setMenu] = useState<MenuState | null>(null)
  const [etags, setEtags] = useState<Map<string, string>>(() => new Map())
  const detailsReturn = useRef<{ jobId: string; block: HTMLElement } | null>(null)
  const closingRef = useRef(false)

  const localeTag = formatLocale(currentLocale())
  const view = openingView(params.get('view'), wide)
  const ready = !prefs.isPending && !prefs.isError
  const zone = effectiveZone(prefs.data?.timezone ?? null)
  const week = weekOf(
    { week_starts_on: prefs.data?.week_starts_on ?? null, work_days: prefs.data?.work_days ?? null },
    window.navigator.language,
  )
  const todayYmd = dateIn(now, zone)
  const date = parseDate(params.get('date')) ?? todayYmd
  const campaign = params.get('campaign') ?? ''

  const days = viewDays(view, date, week.firstDay)
  const ranges = [rangeOf(days, zone)]

  const cal = useCalendarRanges(ready ? ranges : [])
  const pending = usePendingMoves()

  // Remember each job's newest tag while it is loaded, so a dialog can still send one after a refetch drops it.
  const etagsStale = cal.items.some((item) => etags.get(item.job_id) !== item.etag)
  if (etagsStale) {
    const next = new Map(etags)
    for (const item of cal.items) next.set(item.job_id, item.etag)
    setEtags(next)
  }

  const from = ranges[0]?.from ?? ''
  const to = ranges[0]?.to ?? ''
  const visible = applyPending(cal.items, pending, from, to).filter(({ item }) => {
    if (campaign === '') return true
    if (campaign === 'none') return item.campaign_id == null
    return item.campaign_id === campaign
  })
  const detailEntry = details === null ? undefined : visible.find(({ item }) => item.job_id === details.jobId)
  const menuEntry = menu === null ? undefined : visible.find(({ item }) => item.job_id === menu.jobId)
  const detailGone = details !== null && !cal.isPending && detailEntry === undefined
  const menuGone = menu !== null && !cal.isPending && menuEntry === undefined
  if (detailGone) setDetails(null)
  if (menuGone) setMenu(null)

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

  const postName = (item: CalendarItem) => (item.text_head === '' ? t('queue:noText') : item.text_head)
  const addLines = (post: string, ...bodies: ReactNode[]) => {
    setLines((prev) => [...prev, ...bodies.map((body) => ({ post, body }))])
  }
  /** Before a new move: the results of settled ones are old news, but those of moves still in flight belong together. */
  const clearSettled = () => {
    if (pending.size === 0) setLines([])
  }

  const setParam = (name: string, value: string | undefined) => {
    setLines([])
    const next = new URLSearchParams(params)
    if (value === undefined || value === '') next.delete(name)
    else next.set(name, value)
    setParams(next)
  }
  const step = (direction: -1 | 0 | 1) => {
    setParam('date', direction === 0 ? todayYmd : shiftAnchor(view, date, direction))
  }
  const setView = (next: CalendarView) => {
    setParam('view', next)
    rememberView(next, wide)
  }
  const setCampaign = (value: string) => {
    setParam('campaign', value)
  }
  const retry = () => {
    void qc.refetchQueries({ queryKey: key('publishJobs', 'calendar'), type: 'active' })
  }

  const openMove = (item: CalendarItem) => {
    clearSettled()
    setDialog({ jobId: item.job_id, post: postName(item) })
  }

  const applyResult = (item: CalendarItem, at: WallTime, result: MoveResult) => {
    const post = postName(item)
    if (result.kind === 'moved') {
      addLines(
        post,
        t('calendar:moved', { time: wallTimeLabel(at, localeTag) }),
        ...(result.held > 0 ? [t('queue:reschedule.held', { count: result.held })] : []),
      )
    } else if (result.kind === 'held') {
      addLines(post, t('queue:reschedule.held', { count: result.held }))
    } else if (result.kind === 'started') {
      addLines(post, t('calendar:started'))
    } else if (result.kind === 'changed') {
      addLines(post, t('calendar:changed'))
    } else if (result.kind === 'refused') {
      addLines(
        post,
        result.violations.length > 0 ? (
          <ViolationList violations={result.violations} accounts={accounts.data ?? []} />
        ) : (
          result.message
        ),
      )
    } else if (result.kind === 'invalid') {
      addLines(post, t('calendar:invalid'))
    } else if (result.kind === 'offline') {
      addLines(post, result.message)
    } else {
      setDialog({
        jobId: item.job_id,
        post,
        initial: at,
        violations: result.violations,
      })
    }
  }

  const drop = (item: CalendarItem, at: WallTime) => {
    clearSettled()
    // The grid checks each position during the drag; the time can pass between that and the drop.
    if (isPast(at, clock.now())) {
      addLines(postName(item), t('calendar:passed'))
      return
    }
    void move.mutateAsync({ item, at }).then((result) => {
      applyResult(item, at, result)
    })
  }

  const openDetails = (item: CalendarItem, block: HTMLElement) => {
    setMenu(null)
    detailsReturn.current = { jobId: item.job_id, block }
    setDetails({ jobId: item.job_id, anchor: block.getBoundingClientRect() })
  }

  const focusBlock = (jobId: string, block: HTMLElement) => {
    const target = block.isConnected
      ? block
      : [...document.querySelectorAll<HTMLElement>('[data-job-id]')].find((el) => el.dataset.jobId === jobId)
    target?.focus()
  }

  const closeDetails = () => {
    const returnTo = detailsReturn.current
    setDetails(null)
    if (returnTo !== null) focusBlock(returnTo.jobId, returnTo.block)
  }

  const openMenu = (item: CalendarItem, at: { x: number; y: number }, block: HTMLElement) => {
    setDetails(null)
    detailsReturn.current = null
    setMenu({ jobId: item.job_id, at, block })
  }

  const closeMenu = () => {
    const returnTo = menu
    setMenu(null)
    if (returnTo !== null) {
      queueMicrotask(() => {
        focusBlock(returnTo.jobId, returnTo.block)
      })
    }
  }

  const openSlot = (local: string) => {
    const closing = closingRef.current
    closingRef.current = false
    if (closing) return
    void navigate(`/compose/new?at=${local}`)
  }

  const handleGridPointerDown = () => {
    const detailsOpen = details !== null && detailEntry !== undefined
    const menuOpen = menu !== null && menuEntry !== undefined
    closingRef.current = detailsOpen || menuOpen || document.querySelector('.postit-calendar-popover') !== null
  }

  const hiddenCount = view === 'workweek' ? hiddenPosts(visible, days, week, zone) : 0
  const showEmpty = !cal.isPending && cal.error == null && visible.length === 0
  const secondRow = hiddenCount > 0 || showEmpty || lines.length > 0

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
  const campaignName =
    detailEntry?.item.campaign_id == null
      ? null
      : (campaigns.data?.data.find((c) => c.id === detailEntry.item.campaign_id)?.name ?? null)

  return (
    <div data-testid="calendar" className="flex min-w-0 flex-1 flex-col gap-6">
      <div className="shrink-0">
        <PageHeader title={t('calendar:title')}>
          <CalendarToolbar
            view={view}
            date={date}
            today={todayYmd}
            localeTag={localeTag}
            week={week}
            campaign={campaign}
            campaigns={campaigns.data?.data ?? []}
            onStep={step}
            onView={setView}
            onCampaign={setCampaign}
          />
        </PageHeader>
      </div>

      <div className={secondRow ? 'flex shrink-0 flex-col gap-2' : 'sr-only'}>
        {hiddenCount > 0 && (
          <div className="flex flex-wrap items-center gap-2 rounded-lg border border-line bg-raised px-3 py-2 text-sm">
            <span role="status">{t('hidden', { count: hiddenCount })}</span>
            <Button
              type="button"
              variant="outline"
              size="sm"
              onClick={() => {
                setView('week')
              }}
            >
              {t('showWeek')}
            </Button>
          </div>
        )}
        {showEmpty && (
          <p role="status" className="text-sm text-muted-foreground">
            {t('empty')}
          </p>
        )}
        {/* Always mounted: screen readers announce changes inside a live region, not a region that appears. */}
        <div role="status" data-testid="calendar-lines" className={lines.length === 0 ? 'sr-only' : undefined}>
          {lines.length > 0 && (
            <ul className="rounded-xl border border-line bg-raised px-4 py-2 text-sm">
              {lines.map((line, i) => (
                <li key={i} className="flex flex-wrap gap-x-1.5">
                  <span className="font-medium">
                    <bdi dir="auto">{line.post}</bdi>:
                  </span>{' '}
                  <div>{line.body}</div>
                </li>
              ))}
            </ul>
          )}
        </div>
      </div>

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
          <div className="relative min-h-96 flex-1">
            <div className="absolute inset-0" onPointerDownCapture={handleGridPointerDown}>
              <CalendarGrid
                view={view}
                date={date}
                zone={zone}
                localeTag={localeTag}
                week={week}
                items={visible}
                canMove={canMove}
                onOpen={openDetails}
                onMenu={openMenu}
                onDrop={drop}
                onSlot={access.atLeast('edit') ? openSlot : undefined}
              />
            </div>
            {details !== null && detailEntry !== undefined && (
              <PostDetails
                entry={detailEntry}
                anchor={details.anchor}
                zone={zone}
                campaignName={campaignName}
                onMove={
                  canMove && detailEntry.item.status === 'scheduled'
                    ? () => {
                        setDetails(null)
                        detailsReturn.current = null
                        openMove(detailEntry.item)
                      }
                    : undefined
                }
                onClose={closeDetails}
              />
            )}
            {menu !== null && menuEntry !== undefined && (
              <PostMenu
                item={menuEntry.item}
                at={menu.at}
                onMove={
                  canMove && menuEntry.item.status === 'scheduled'
                    ? () => {
                        setMenu(null)
                        openMove(menuEntry.item)
                      }
                    : undefined
                }
                onClose={closeMenu}
              />
            )}
          </div>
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
            addLines(dialog?.post ?? '', t('queue:reschedule.held', { count: outcome.failed.length }))
          }
        }}
      />
    </div>
  )
}
