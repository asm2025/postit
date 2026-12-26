import { retryRateLimited } from '@/api/queryClient'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect, useState } from 'react'
import { useApi } from '@/api/ApiContext'
import { useCachedQuery } from '@/api/cachedQuery'
import { unwrap, unwrapWithEtag } from '@/api/client'
import type { components } from '@/api/schema'
import { sleep, useClock } from '@/lib/clock'
import { useWsKey, type WsKey } from '@/workspace/keys'
import { TERMINAL, type Delivery } from './deliveryStates'

export type PublishJob = components['schemas']['PublishJobDto']
export type ScheduleInputWire = components['schemas']['ScheduleInput']

/** A job as the server last sent it, with the `ETag` a reschedule must send back. */
export interface TaggedJob {
  job: PublishJob
  etag: string | null
}

/** How long to wait before the next read, given how long the page has been polling: 5 s, then 10, 20, and 30 at most. */
export function pollInterval(elapsedMs: number): number {
  if (elapsedMs < 60_000) return 5_000
  if (elapsedMs < 120_000) return 10_000
  if (elapsedMs < 180_000) return 20_000
  return 30_000
}

/** Two minutes before its time a scheduled job starts being read again. */
const WAKE_BEFORE_MS = 120_000

export const isOpen = (job: PublishJob): boolean => job.deliveries.some((d) => !TERMINAL.includes(d.state))

/** Resolves when the tab is visible: now, or once it becomes so. */
function visible(): Promise<void> {
  if (typeof document === 'undefined' || !document.hidden) return Promise.resolve()
  return new Promise((resolve) => {
    const on = () => {
      if (!document.hidden) {
        document.removeEventListener('visibilitychange', on)
        resolve()
      }
    }
    document.addEventListener('visibilitychange', on)
  })
}

const jobKey = (key: WsKey, id: string) => key('publishJobs', 'one', id)

/**
 * One job with its deliveries, kept fresh while any delivery can still change and the tab is visible. The wait
 * between reads comes from the clock, not from timers of the query library, so tests move time by hand. A job
 * scheduled for later is left alone until two minutes before its time.
 */
export function usePublishJob(id: string) {
  const api = useApi()
  const key = useWsKey()
  const clock = useClock()
  const [startedAt] = useState(() => clock.now())
  const query = useQuery({
    queryKey: jobKey(key, id),
    retry: retryRateLimited,
    staleTime: Infinity,
    queryFn: async (): Promise<TaggedJob> => {
      const { data, etag } = await unwrapWithEtag(api.GET('/api/v1/publish-jobs/{id}', { params: { path: { id } } }))
      return { job: data, etag }
    },
  })
  const { refetch } = query
  const job = query.data?.job
  const updated = Math.max(query.dataUpdatedAt, query.errorUpdatedAt)

  useEffect(() => {
    if (!job || !isOpen(job)) return
    const controller = new AbortController()
    const now = clock.now()
    const wakeAt = job.status === 'scheduled' ? Date.parse(job.scheduled_at) - WAKE_BEFORE_MS : Number.NEGATIVE_INFINITY
    const delay = wakeAt > now ? wakeAt - now : pollInterval(now - Math.max(startedAt, wakeAt))
    sleep(clock, delay, controller.signal)
      .then(visible)
      .then(() => {
        if (!controller.signal.aborted) void refetch()
      })
      .catch(() => undefined)
    return () => {
      controller.abort()
    }
    // A new answer (or error) schedules the next read.
  }, [job, updated, clock, startedAt, refetch])

  return query
}

/**
 * The job `usePublishJob` loaded, read from the cache: it never sends a request and never polls. The page's
 * hook owns the poll loop, and a second caller of it would start another and cancel the page's fetch in flight.
 */
export function usePublishJobCached(id: string) {
  const key = useWsKey()
  return useCachedQuery<TaggedJob>(jobKey(key, id))
}

function useRefresh() {
  const qc = useQueryClient()
  const key = useWsKey()
  // Invalidating refetches the job being shown, once, along with the lists that mention it.
  return () => {
    void qc.invalidateQueries({ queryKey: key('publishJobs') })
  }
}

/** Moves a scheduled job. The answer is a bare outcome with no `ETag`, so the job is read again for its next one. */
export function useRescheduleJob(id: string) {
  const api = useApi()
  const refresh = useRefresh()
  return useMutation({
    // Never queue a move while offline: the dialog stays open until the answer, and a late one would be a surprise.
    networkMode: 'always',
    mutationFn: ({ etag, at }: { etag: string | null; at: ScheduleInputWire }) =>
      unwrap(
        api.PATCH('/api/v1/publish-jobs/{id}', {
          params: { path: { id } },
          headers: { 'If-Match': etag ?? '' },
          body: { at },
        }),
      ),
    onSuccess: refresh,
    // A refusal means the job moved on (another tab, the worker): read it again once.
    onError: refresh,
  })
}

export function useCancelJob(id: string) {
  const api = useApi()
  const refresh = useRefresh()
  return useMutation({
    mutationFn: () => unwrap(api.POST('/api/v1/publish-jobs/{id}/cancel', { params: { path: { id } } })),
    onSuccess: refresh,
    onError: refresh,
  })
}

export function useCancelDelivery() {
  const api = useApi()
  const refresh = useRefresh()
  return useMutation({
    mutationFn: (id: string) => unwrap(api.POST('/api/v1/deliveries/{id}/cancel', { params: { path: { id } } })),
    onSuccess: refresh,
    onError: refresh,
  })
}

export function useRetryDelivery() {
  const api = useApi()
  const refresh = useRefresh()
  return useMutation({
    mutationFn: ({ id, acknowledge }: { id: string; acknowledge: boolean }) =>
      unwrap(
        api.POST('/api/v1/deliveries/{id}/retry', {
          params: { path: { id } },
          body: { confirm: true, ...(acknowledge ? { acknowledge_outcome_unknown: true } : {}) },
        }),
      ),
    onSuccess: refresh,
    // A refusal means the job moved on: read it again once so the page shows the truth.
    onError: refresh,
  })
}

export function useAgreeSmallerCopies() {
  const api = useApi()
  const refresh = useRefresh()
  return useMutation({
    mutationFn: ({ id, mediaIds }: { id: string; mediaIds: string[] }) =>
      unwrap(
        api.POST('/api/v1/deliveries/{id}/agree-smaller-copies', {
          params: { path: { id } },
          body: { confirm: true, media_ids: mediaIds },
        }),
      ),
    onSuccess: refresh,
    // A refusal means the job moved on: read it again once so the page shows the truth.
    onError: refresh,
  })
}

export function useResolveDelivery() {
  const api = useApi()
  const refresh = useRefresh()
  return useMutation({
    mutationFn: ({ id, outcome }: { id: string; outcome: 'published' | 'failed' }) =>
      unwrap(api.POST('/api/v1/deliveries/{id}/resolve', { params: { path: { id } }, body: { outcome } })),
    onSuccess: refresh,
    onError: refresh,
  })
}

export type { Delivery }
