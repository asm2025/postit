import { useMutation, useMutationState, useQueries, useQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect, useRef } from 'react'
import { useApi } from '@/api/ApiContext'
import { unwrap } from '@/api/client'
import { ApiError, messageFor } from '@/api/errors'
import type { components } from '@/api/schema'
import { scheduleInstant } from '@/components/kit/ScheduleInput'
import type { Violation } from '@/components/kit/ViolationList'
import { useNow } from '@/lib/clock'
import { useWsKey, type WsKey } from '@/workspace/keys'
import type { WallTime } from './moves'

export type CalendarItem = components['schemas']['CalendarItemDto']

export interface DayItem {
  item: CalendarItem
  pending: boolean
}

/** The key of one calendar range, under `publishJobs` so every job write refreshes it. */
export function calendarKey(key: WsKey, from: string, to: string) {
  return key('publishJobs', 'calendar', from, to)
}

/** What a move did, as the calendar shows it: it never throws to the caller. */
export type MoveResult =
  | { kind: 'moved'; held: number }
  /** Nothing moved: every platform holding the post refused, and the server kept the old time. */
  | { kind: 'held'; held: number }
  | { kind: 'started' }
  | { kind: 'changed' }
  | { kind: 'pickTime'; violations: Violation[] }
  | { kind: 'refused'; message: string; violations: Violation[] }
  | { kind: 'offline'; message: string }

/** The items of the requested ranges: known kinds only, merged by job, soonest first. */
export function useCalendarRanges(ranges: { from: string; to: string }[]) {
  const api = useApi()
  const key = useWsKey()
  const qc = useQueryClient()
  const now = useNow(60_000)
  const queries = useQueries({
    queries: ranges.map((range) => ({
      queryKey: calendarKey(key, range.from, range.to),
      queryFn: () =>
        unwrap(
          api.GET('/api/v1/calendar', {
            params: { query: { from: range.from, to: range.to } },
          }),
        ),
      staleTime: 30_000,
      refetchOnWindowFocus: true,
    })),
  })

  // One refresh every 60 s on the clock, while the tab is visible. The first run is the mount itself.
  const last = useRef(now)
  useEffect(() => {
    if (now === last.current || document.hidden) return
    last.current = now
    // Only the ranges on screen: refetching the others would also restart their expiry, so they would never leave.
    void qc.refetchQueries({ queryKey: key('publishJobs', 'calendar'), type: 'active' })
  }, [now, qc, key])

  const byJob = new Map<string, CalendarItem>()
  for (const query of queries) {
    for (const item of query.data?.items ?? []) {
      const kind: string = item.kind
      if (kind === 'job') byJob.set(item.job_id, item)
    }
  }
  const items = [...byJob.values()].sort(
    (a, b) => Date.parse(a.scheduled_at) - Date.parse(b.scheduled_at) || a.job_id.localeCompare(b.job_id),
  )
  return {
    items,
    isPending: queries.some((q) => q.isPending),
    error: queries.find((q) => q.error)?.error ?? null,
  }
}

/** One post's content, as the calendar's enlarged block shows it. Its key is apart from the composer's own entry. */
export function useCalendarPost(postId: string | null) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('publishJobs', 'calendar', 'post', postId),
    enabled: postId !== null,
    staleTime: 30_000,
    queryFn: () => unwrap(api.GET('/api/v1/posts/{id}', { params: { path: { id: postId ?? '' } } })),
  })
}

export interface MoveVars {
  item: CalendarItem
  at: WallTime
}

/** Moves a scheduled item to a wall time in its zone, as an overlay mutation. */
export function useMoveCalendarItem() {
  const api = useApi()
  const key = useWsKey()
  const qc = useQueryClient()
  return useMutation({
    mutationKey: key('publishJobs', 'calendar', 'move'),
    // Never queue the move while offline: it must fail at once and tell the user.
    networkMode: 'always',
    mutationFn: async ({ item, at }: MoveVars): Promise<MoveResult> => {
      try {
        if (scheduleInstant(at) === null) return { kind: 'offline', message: messageFor(at) }
        const outcome = await unwrap(
          api.PATCH('/api/v1/publish-jobs/{id}', {
            params: { path: { id: item.job_id } },
            headers: { 'If-Match': item.etag },
            body: { at },
          }),
        )
        const held = outcome.failed.length
        return { kind: outcome.moved.length === 0 && held > 0 ? 'held' : 'moved', held }
      } catch (e) {
        if (e instanceof ApiError) {
          const violations = e.violations as Violation[]
          if (e.status === 409 && e.code === 'not_reschedulable') return { kind: 'started' }
          if (e.status === 412) return { kind: 'changed' }
          if (
            e.status === 422 &&
            violations.some((v) => v.code === 'schedule_time_ambiguous' || v.code === 'schedule_time_nonexistent')
          ) {
            return { kind: 'pickTime', violations }
          }
          return { kind: 'refused', message: messageFor(e), violations }
        }
        return { kind: 'offline', message: messageFor(e) }
      }
    },
    // A moved item stays pending until the refetch lands, so it never flashes back. Any other answer ends the move
    // at once: waiting would hold a refused item on the wrong day for as long as the refetch fails and retries.
    onSettled: async (result) => {
      const refetched = qc.invalidateQueries({ queryKey: key('publishJobs') })
      if (result?.kind === 'moved') await refetched
    },
  })
}

/** The moves in flight, keyed by job: the optimistic positions drawn over every range. */
export function usePendingMoves(): Map<string, { item: CalendarItem; scheduledAt: string }> {
  const key = useWsKey()
  const moves = useMutationState({
    filters: { mutationKey: key('publishJobs', 'calendar', 'move'), status: 'pending' },
    select: (mutation) => mutation.state.variables as MoveVars | undefined,
  })
  const pending = new Map<string, { item: CalendarItem; scheduledAt: string }>()
  for (const vars of moves) {
    if (!vars) continue
    const ms = scheduleInstant(vars.at)
    pending.set(vars.item.job_id, {
      item: vars.item,
      scheduledAt: ms === null ? vars.item.scheduled_at : new Date(ms).toISOString(),
    })
  }
  return pending
}

/**
 * One range's items with the pending moves drawn over them: a moving item is dropped from where it was and shown
 * on its new day when that day falls in `[from, to)`. Every range draws the same overlay, so they agree.
 */
export function applyPending(
  items: CalendarItem[],
  pending: Map<string, { item: CalendarItem; scheduledAt: string }>,
  from: string,
  to: string,
): DayItem[] {
  const fromMs = Date.parse(from)
  const toMs = Date.parse(to)
  const byJob = new Map<string, DayItem>()
  for (const item of items) {
    if (pending.has(item.job_id)) continue
    byJob.set(item.job_id, { item, pending: false })
  }
  for (const { item, scheduledAt } of pending.values()) {
    const ms = Date.parse(scheduledAt)
    if (ms >= fromMs && ms < toMs) {
      byJob.set(item.job_id, { item: { ...item, scheduled_at: scheduledAt }, pending: true })
    }
  }
  return [...byJob.values()].sort(
    (a, b) =>
      Date.parse(a.item.scheduled_at) - Date.parse(b.item.scheduled_at) || a.item.job_id.localeCompare(b.item.job_id),
  )
}
