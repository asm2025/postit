import type { ReactNode } from 'react'
import { useCallback, useEffect, useMemo, useRef, useState, type MouseEvent as ReactMouseEvent } from 'react'
import { useTranslation } from 'react-i18next'
import FullCalendar, {
  useCalendarController,
  type AllowFunc,
  type CalendarOptions,
  type DateClickInfo,
  type DatesSetInfo,
  type DidMountHandler,
  type EventClickInfo,
  type EventDisplayInfo,
  type EventDropInfo,
  type EventInput,
  type PluginInput,
} from '@fullcalendar/react'
import dayGridPlugin from '@fullcalendar/react/daygrid'
import interactionPlugin from '@fullcalendar/react/interaction'
import listPlugin from '@fullcalendar/react/list'
import timeGridPlugin from '@fullcalendar/react/timegrid'
import breezyThemePlugin from '@fullcalendar/react/themes/breezy'
import type { Week } from '@/features/me/week'
import { useClock } from '@/lib/clock'
import { addDays, dateIn, startOfDay, type Ymd } from '@/lib/zone'
import { PostBlock } from './PostBlock'
import { menuPoint, notePointerType } from './PostMenu'
import { dragTarget, openingScroll, slotTime, type WallTime } from './moves'
import type { CalendarItem, DayItem } from './queries'
import { AGENDA_DAYS, type CalendarView } from './range'
import { centerOffset, gridMinWidth, startEdgeScroll } from './sideScroll'
import '@fullcalendar/react/skeleton.css'
import '@fullcalendar/react/themes/breezy/theme.css'
import './calendar.css'

export interface CalendarGridProps {
  view: CalendarView
  date: Ymd
  zone: string
  localeTag: string
  week: Week
  items: DayItem[]
  /** Whether the caller may move posts at all. */
  canMove: boolean
  onOpen: (item: CalendarItem, block: HTMLElement) => void
  onMenu: (item: CalendarItem, at: { x: number; y: number }, block: HTMLElement) => void
  onDrop: (item: CalendarItem, at: WallTime) => void
  /** Absent when the caller cannot write posts. */
  onSlot?: (local: string) => void
}

const PLUGINS: PluginInput[] = [breezyThemePlugin, dayGridPlugin, timeGridPlugin, listPlugin, interactionPlugin]

const VIEW_TYPES: Record<CalendarView, string> = {
  month: 'dayGridMonth',
  week: 'timeGridWeek',
  workweek: 'workweek',
  agenda: 'agenda',
}

const QUARTER_HOUR_MS = 15 * 60_000

/** The scroll time a Week view opens at, recomputed only when the view or the date changes. */
export function useOpeningScroll(view: CalendarView, date: Ymd, zone: string): string {
  const clock = useClock()
  const [held, setHeld] = useState(() => ({
    view,
    date,
    zone,
    scroll: openingScroll(clock.now(), zone),
  }))
  if (held.view !== view || held.date !== date || held.zone !== zone) {
    const next = { view, date, zone, scroll: openingScroll(clock.now(), zone) }
    setHeld(next)
    return next.scroll
  }
  return held.scroll
}

/** An event ends 15 minutes after it starts, or at the next local midnight if that comes first. */
function eventEnd(scheduledAt: string, zone: string): string {
  const start = Date.parse(scheduledAt)
  const midnight = startOfDay(addDays(dateIn(start, zone), 1), zone)
  return new Date(Math.min(start + QUARTER_HOUR_MS, midnight)).toISOString()
}

/** "+2 more" in its own direction: it starts with no direction, so a right-to-left page would read "more 2+". */
const renderMoreLink = (info: { text: string }): ReactNode => <bdi dir="auto">{info.text}</bdi>

/** The calendar grid drawn by FullCalendar, in postit's colors and controlled by its caller. */
export function CalendarGrid({
  view,
  date,
  zone,
  localeTag,
  week,
  items,
  canMove,
  onOpen,
  onMenu,
  onDrop,
  onSlot,
}: CalendarGridProps) {
  const { t } = useTranslation('calendar')
  const clock = useClock()
  const controller = useCalendarController()
  const frameRef = useRef<HTMLDivElement>(null)
  const rafRef = useRef<number[]>([])
  const centeredRef = useRef<string | null>(null)
  const stopEdgeRef = useRef<(() => void) | null>(null)
  const pickedRef = useRef<CalendarItem | null>(null)

  const scrollTime = useOpeningScroll(view, date, zone)
  const workDaysKey = week.workDays.join(',')
  const hiddenDays = useMemo(() => {
    const workDays = new Set(workDaysKey === '' ? [] : workDaysKey.split(',').map(Number))
    return [0, 1, 2, 3, 4, 5, 6].filter((day) => !workDays.has(day))
  }, [workDaysKey])
  const views = useMemo<NonNullable<CalendarOptions['views']>>(
    () => ({
      dayGridMonth: {},
      timeGridWeek: {},
      workweek: { type: 'timeGrid', duration: { weeks: 1 }, hiddenDays },
      agenda: { type: 'list', duration: { days: AGENDA_DAYS } },
    }),
    [hiddenDays],
  )

  const now = useCallback(() => clock.now(), [clock])
  const eventAllow = useCallback<AllowFunc>((span) => span.start.getTime() > clock.now(), [clock])

  const events = useMemo<EventInput[]>(
    () =>
      items.map(({ item, pending }) => ({
        id: item.job_id,
        start: item.scheduled_at,
        end: eventEnd(item.scheduled_at, zone),
        title: item.text_head,
        editable: canMove && item.status === 'scheduled' && !pending && view !== 'agenda',
        durationEditable: false,
        className: 'postit-calendar-event',
        extendedProps: { entry: { item, pending } satisfies DayItem },
      })),
    [items, canMove, view, zone],
  )
  const byJob = useMemo(() => new Map(items.map(({ item }) => [item.job_id, item])), [items])

  const renderEvent = useCallback(
    (info: EventDisplayInfo): ReactNode => <PostBlock entry={info.event.extendedProps.entry as DayItem} zone={zone} />,
    [zone],
  )

  const handleEventMount = useCallback<DidMountHandler<EventDisplayInfo>>((info) => {
    info.el.dataset.jobId = info.event.id
  }, [])

  const handleEventClick = (info: EventClickInfo) => {
    const item = byJob.get(info.event.id)
    if (!item) return
    onOpen(item, info.el.closest<HTMLElement>('[data-job-id]') ?? info.el)
  }

  const handleEventDrop = (info: EventDropInfo) => {
    info.revert()
    // The item as it was picked up, with its tag: a change that a refetch brought in during the drag, or that took
    // the post away, is then refused by the server instead of overwritten unseen.
    const picked = pickedRef.current
    pickedRef.current = null
    const item = picked?.job_id === info.event.id ? picked : byJob.get(info.event.id)
    if (!item) return
    onDrop(
      item,
      dragTarget(item.scheduled_at, zone, {
        days: info.delta.days,
        milliseconds: info.delta.milliseconds,
      }),
    )
  }

  const handleDateClick = (info: DateClickInfo) => {
    const local = slotTime(info.date.getTime(), zone, view, clock.now())
    if (local !== null) onSlot?.(local)
  }

  const stopEdgeScroll = () => {
    stopEdgeRef.current?.()
    stopEdgeRef.current = null
  }
  const handleDragStart = (info: { event: { id: string } }) => {
    pickedRef.current = byJob.get(info.event.id) ?? null
    stopEdgeScroll()
    const frame = frameRef.current
    if (frame) stopEdgeRef.current = startEdgeScroll(frame)
  }
  const handleDragStop = () => {
    stopEdgeScroll()
  }

  const cancelCenterFrames = () => {
    for (const id of rafRef.current) cancelAnimationFrame(id)
    rafRef.current = []
  }
  const handleDatesSet = (info: DatesSetInfo) => {
    const key = `${info.view.type}:${info.start.toISOString()}:${info.end.toISOString()}`
    if (centeredRef.current === key) return
    centeredRef.current = key
    cancelCenterFrames()
    const today = dateIn(clock.now(), zone)
    const first = requestAnimationFrame(() => {
      const second = requestAnimationFrame(() => {
        const frame = frameRef.current
        if (!frame) return
        const cell = frame.querySelector<HTMLElement>(`[data-date="${today}"]`)
        if (!cell) return
        frame.scrollLeft += centerOffset(frame.getBoundingClientRect(), cell.getBoundingClientRect())
      })
      rafRef.current.push(second)
    })
    rafRef.current.push(first)
  }

  const handleContextMenu = (event: ReactMouseEvent<HTMLDivElement>) => {
    const target = event.target instanceof Element ? event.target : null
    const block = target?.closest<HTMLElement>('[data-job-id]') ?? null
    if (!block) return
    event.preventDefault()
    const jobId = block.dataset.jobId
    const item = jobId === undefined ? undefined : byJob.get(jobId)
    if (!item) return
    const at = menuPoint(event.nativeEvent, block)
    if (!at) return
    onMenu(item, at, block)
  }

  const moreLinkText = useCallback((num: number) => t('more', { count: num }), [t])

  const shownView = controller.view?.type
  useEffect(() => {
    if (shownView === undefined) return
    const wanted = VIEW_TYPES[view]
    if (shownView !== wanted) controller.changeView(wanted)
    const current = controller.getDate()?.getTime()
    if (current === undefined || Number.isNaN(current) || dateIn(current, zone) !== date) {
      controller.gotoDate(date)
    }
  }, [controller, shownView, view, date, zone])

  useEffect(() => {
    return () => {
      for (const id of rafRef.current) cancelAnimationFrame(id)
      rafRef.current = []
      // A guard canceled by this cleanup (a StrictMode remount) must let the next datesSet center again.
      centeredRef.current = null
      stopEdgeRef.current?.()
      stopEdgeRef.current = null
    }
  }, [])

  const direction = document.documentElement.dir === 'rtl' ? 'rtl' : 'ltr'
  const minWidth = gridMinWidth(view, week.workDays.length)

  return (
    <div
      ref={frameRef}
      className="postit-calendar-frame"
      style={{ overflowX: 'auto', height: '100%' }}
      onContextMenu={handleContextMenu}
      onPointerDownCapture={(event) => {
        notePointerType((event.nativeEvent as { pointerType?: string }).pointerType ?? null)
      }}
      onKeyDownCapture={() => {
        notePointerType(null)
      }}
    >
      <div style={{ minWidth, height: '100%' }}>
        <FullCalendar
          plugins={PLUGINS}
          initialView={VIEW_TYPES[view]}
          initialDate={date}
          controller={controller}
          views={views}
          headerToolbar={false}
          allDaySlot={false}
          eventDurationEditable={false}
          timeZone={zone}
          locale={localeTag}
          firstDay={week.firstDay}
          direction={direction}
          now={now}
          slotDuration="00:15:00"
          snapDuration="00:15:00"
          slotHeaderInterval="01:00:00"
          slotMinHeight={22}
          scrollTime={scrollTime}
          dayMaxEvents={3}
          eventMaxStack={3}
          eventDisplay="block"
          nowIndicator
          height="100%"
          eventLongPressDelay={500}
          eventAllow={eventAllow}
          events={events}
          eventContent={renderEvent}
          eventDidMount={handleEventMount}
          eventClick={handleEventClick}
          eventDrop={handleEventDrop}
          dateClick={handleDateClick}
          datesSet={handleDatesSet}
          eventDragStart={handleDragStart}
          eventDragStop={handleDragStop}
          scopeClass="postit-fc"
          popoverClass="postit-calendar-popover"
          moreLinkClass="postit-calendar-more"
          moreLinkInnerClass="postit-calendar-more-inner"
          popoverCloseClass="postit-calendar-close"
          moreLinkText={moreLinkText}
          moreLinkContent={renderMoreLink}
          closeHint={t('close')}
          noEventsText=""
        />
      </div>
    </div>
  )
}
