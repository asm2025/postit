import {
  DndContext,
  DragOverlay,
  KeyboardSensor,
  PointerSensor,
  pointerWithin,
  rectIntersection,
  useDroppable,
  useSensor,
  useSensors,
  type CollisionDetection,
  type DragEndEvent,
  type DragStartEvent,
  type KeyboardCoordinateGetter,
} from '@dnd-kit/core'
import { GripVertical } from 'lucide-react'
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import { scheduleInstant } from '@/components/kit/ScheduleInput'
import { currentLocale } from '@/i18n'
import { formatLocale } from '@/i18n/locales'
import { dateIn, moveToDay, type Ymd } from '@/lib/zone'
import { CalendarItemDragContext, CalendarItemPreview } from './CalendarItem'
import type { CalendarItem } from './queries'
import type { CalendarView } from './range'

interface DayDndState {
  activeItem: CalendarItem | null
  zone: string
  todayYmd: Ymd
  nowMs: number
}

const DayDndContext = createContext<DayDndState | null>(null)

function dayLabel(ymd: Ymd, localeTag: string): string {
  return new Intl.DateTimeFormat(localeTag, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    timeZone: 'UTC',
  }).format(new Date(`${ymd}T00:00:00Z`))
}

/**
 * Pointer drags only land on the day under the pointer. Falling back to the overlap rule for a pointer drag would
 * drop on a neighbor of a refused or own day, so the keyboard uses overlap and the pointer uses point-in-rect.
 */
export const dayCollision: CollisionDetection = (args) => {
  if (args.pointerCoordinates) return pointerWithin(args)
  return rectIntersection(args)
}

/** The target day a dragged item may drop on: not before today, not its own day, and not a past time today. */
export function canDropOn(item: CalendarItem, target: Ymd, todayYmd: Ymd, zone: string, nowMs: number): boolean {
  if (target < todayYmd) return false
  if (target === dateIn(Date.parse(item.scheduled_at), zone)) return false
  if (target === todayYmd) {
    const at = scheduleInstant(moveToDay(item.scheduled_at, zone, target))
    if (at === null || at <= nowMs) return false
  }
  return true
}

/** Arrow keys move a whole day, and a whole week up or down in the month view. */
export function dayCoordinates(view: CalendarView): KeyboardCoordinateGetter {
  return (event, { currentCoordinates, context }) => {
    const code = event.code
    const horizontal = code === 'ArrowLeft' || code === 'ArrowRight'
    const vertical = code === 'ArrowUp' || code === 'ArrowDown'
    if (!horizontal && !vertical) return undefined
    if (vertical && view !== 'month') return currentCoordinates
    const collision = context.collisionRect
    if (!collision) return undefined
    const enabled = context.droppableContainers.getEnabled().flatMap((container) => {
      const rect = context.droppableRects.get(container.id)
      return rect ? [{ id: container.id, rect }] : []
    })
    if (enabled.length === 0) return currentCoordinates
    const centerX = collision.left + collision.width / 2
    const centerY = collision.top + collision.height / 2
    let candidates: typeof enabled
    if (horizontal) {
      const row = enabled.filter(({ rect }) => rect.top <= centerY && centerY <= rect.bottom)
      candidates = row.filter(({ rect }) => {
        const cx = rect.left + rect.width / 2
        return code === 'ArrowRight' ? cx > centerX : cx < centerX
      })
    } else {
      const column = enabled.filter(({ rect }) => rect.left <= centerX && centerX <= rect.right)
      candidates = column.filter(({ rect }) => {
        const cy = rect.top + rect.height / 2
        return code === 'ArrowDown' ? cy > centerY : cy < centerY
      })
    }
    if (candidates.length === 0) return currentCoordinates
    const distance = ({ rect }: (typeof enabled)[number]) => {
      const dx = rect.left + rect.width / 2 - centerX
      const dy = rect.top + rect.height / 2 - centerY
      return horizontal ? Math.abs(dx) : Math.abs(dy)
    }
    const target = candidates.reduce((best, cell) => (distance(cell) < distance(best) ? cell : best))
    return {
      x: target.rect.left + target.rect.width / 2 - collision.width / 2,
      y: target.rect.top + target.rect.height / 2 - collision.height / 2,
    }
  }
}

interface CalendarDndProps {
  view: CalendarView
  zone: string
  todayYmd: Ymd
  nowMs: number
  onDrop: (item: CalendarItem, target: Ymd) => void
  children: ReactNode
}

/** The drag context around the calendar views: sensors, collision rule, announcements, and the drop. */
export function CalendarDnd({ view, zone, todayYmd, nowMs, onDrop, children }: CalendarDndProps) {
  const { t } = useTranslation(['calendar', 'queue'])
  const [activeItem, setActiveItem] = useState<CalendarItem | null>(null)
  const sensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(KeyboardSensor, {
      coordinateGetter: dayCoordinates(view),
      keyboardCodes: { start: ['Space'], cancel: ['Escape', 'Tab'], end: ['Space'] },
    }),
  )
  const tag = formatLocale(currentLocale())
  const textOf = (item: CalendarItem) => (item.text_head === '' ? t('queue:noText') : item.text_head)
  const itemOf = (event: DragStartEvent) => event.active.data.current?.item as CalendarItem | undefined
  const targetOf = (event: DragEndEvent) => event.over?.data.current?.ymd as Ymd | undefined

  const state = useMemo<DayDndState>(() => ({ activeItem, zone, todayYmd, nowMs }), [activeItem, zone, todayYmd, nowMs])

  return (
    <DndContext
      sensors={sensors}
      collisionDetection={dayCollision}
      accessibility={{
        announcements: {
          onDragStart: ({ active }) => {
            const item = active.data.current?.item as CalendarItem | undefined
            return item ? t('calendar:drag.picked', { text: textOf(item) }) : undefined
          },
          onDragOver: ({ over }) => {
            const ymd = over?.data.current?.ymd as Ymd | undefined
            return ymd ? t('calendar:drag.over', { day: dayLabel(ymd, tag) }) : undefined
          },
          onDragEnd: ({ over }) => {
            const ymd = over?.data.current?.ymd as Ymd | undefined
            return ymd ? t('calendar:drag.dropped', { day: dayLabel(ymd, tag) }) : t('calendar:drag.canceled')
          },
          onDragCancel: () => t('calendar:drag.canceled'),
        },
        screenReaderInstructions: { draggable: t('calendar:drag.instructions') },
      }}
      onDragStart={(event) => {
        setActiveItem(itemOf(event) ?? null)
      }}
      onDragEnd={(event) => {
        const target = targetOf(event)
        setActiveItem(null)
        // The item as it was picked up, with its tag: a change that a refetch brought in during the drag, or that took
        // the row away, is then refused by the server instead of overwritten unseen.
        if (activeItem && target) onDrop(activeItem, target)
      }}
      onDragCancel={() => {
        setActiveItem(null)
      }}
    >
      <DayDndContext.Provider value={state}>{children}</DayDndContext.Provider>
      {/* Drawn over the page: inside the grid's scroll box the dragged row would widen the box, and auto-scroll would
          then chase its end forever. */}
      {createPortal(
        <DragOverlay dropAnimation={null}>
          {activeItem && <CalendarItemPreview item={activeItem} zone={zone} />}
        </DragOverlay>,
        document.body,
      )}
    </DndContext>
  )
}

/** A day cell the dragged item may drop on; a refused day is not a droppable target. */
export function DroppableDay({ ymd, children }: { ymd: Ymd; children: ReactNode }) {
  const state = useContext(DayDndContext)
  const accepts = state?.activeItem != null && canDropOn(state.activeItem, ymd, state.todayYmd, state.zone, state.nowMs)
  const { setNodeRef } = useDroppable({
    id: `calendar-day-${ymd}`,
    disabled: !accepts,
    data: { ymd },
  })
  return (
    <div ref={setNodeRef} data-day={ymd} className="flex flex-col">
      {children}
    </div>
  )
}

/**
 * Keeps keyboard focus on a dropped item. Its row remounts under the new day, and again under the old one when the
 * move is refused, which would leave focus on the document body. Returns the function a drop calls with its job.
 */
export function useDropFocus(
  pending: Map<string, { scheduledAt: string }>,
  items: CalendarItem[],
  zone: string,
): (jobId: string) => void {
  const kept = useRef<{ jobId: string; started: boolean } | null>(null)
  // After every render: the row can remount on any of them until the move settles.
  useEffect(() => {
    const want = kept.current
    if (!want) return
    const moving = pending.get(want.jobId)
    if (moving) want.started = true
    const at = moving?.scheduledAt ?? items.find((i) => i.job_id === want.jobId)?.scheduled_at
    const day = at === undefined ? null : dateIn(Date.parse(at), zone)
    const cell = day === null ? null : document.querySelector<HTMLElement>(`[data-day="${day}"]`)
    // A crowded day hides the item behind its "+N more" button.
    const home =
      cell?.querySelector<HTMLElement>(`[data-drag-handle="${CSS.escape(want.jobId)}"]`) ??
      cell?.querySelector<HTMLElement>('[data-day-more]')
    const lost = document.activeElement === null || document.activeElement === document.body
    if (lost) home?.focus({ preventScroll: true })
    else if (want.started && document.activeElement !== home) kept.current = null
    if (want.started && !moving) kept.current = null
  })
  return useCallback((jobId: string) => {
    kept.current = { jobId, started: false }
  }, [])
}

/* eslint-disable react-hooks/refs -- the handle reads the activator API the row published for it. */
/** The drag handle: the only part of a row that starts a drag or carries the button role. */
export function DragHandle({ item }: { item: CalendarItem }) {
  const { t } = useTranslation(['calendar', 'queue'])
  const drag = useContext(CalendarItemDragContext)
  if (!drag) return null
  const text = item.text_head === '' ? t('queue:noText') : item.text_head
  return (
    <Button
      ref={drag.setActivatorNodeRef}
      type="button"
      variant="ghost"
      size="icon-sm"
      className="touch-none cursor-grab aria-disabled:cursor-default"
      data-drag-handle={item.job_id}
      {...drag.listeners}
      {...drag.attributes}
      aria-label={t('calendar:drag.handle', { text })}
    >
      <GripVertical aria-hidden="true" />
    </Button>
  )
}
/* eslint-enable react-hooks/refs */
